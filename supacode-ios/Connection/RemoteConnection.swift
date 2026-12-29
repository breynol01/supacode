@preconcurrency import Citadel
import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOSSH
import SupacodeRemoteKit

enum RemoteConnectionError: LocalizedError, Equatable {
  case notConfigured
  case authenticationRejected
  case commandFailed(exitCode: Int, message: String)
  case unsupportedMac(protocolVersion: Int)
  /// Fork (remote hardening): the command outlived `RemoteConnection.commandDeadline`;
  /// its channel was closed so sshd hung up the CLI (#102).
  case timedOut(seconds: Int)

  var errorDescription: String? {
    switch self {
    case .notConfigured:
      "Add your Mac's address and user name in Settings."
    case .authenticationRejected:
      "The Mac rejected this device's key. Add the public key from Settings to ~/.ssh/authorized_keys on the Mac, "
        + "and make sure your home folder and ~/.ssh aren't writable by others."
    case .commandFailed(let exitCode, let message):
      message.isEmpty ? "The command failed on the Mac (exit \(exitCode))." : message
    case .unsupportedMac(let version):
      "The Mac runs a newer Supacode (remote protocol \(version)). Update Supacode Remote."
    case .timedOut(let seconds):
      "The Mac didn't finish the command within \(seconds) s."
    }
  }
}

/// One shared SSH connection to the Mac. Control commands run as short exec
/// channels multiplexed on it; terminals open PTY channels on the same session.
/// Reconnects lazily: any call after a drop dials again.
actor RemoteConnection {
  static let shared = RemoteConnection()

  private var client: SSHClient?
  private var connectedConfig: HostConfig?
  /// The address the live connection used (primary or fallback).
  private(set) var connectedHost: String?

  /// Fork (remote hardening): the address that connected last, kept across
  /// disconnects so the next connect dials it first (#141).
  private var lastConnected = LastConnected()

  struct LastConnected {
    private var entry: (config: HostConfig, host: String)?

    mutating func record(_ host: String, for config: HostConfig) {
      entry = (config, host)
    }

    /// Nil for any other config: its addresses were never dialed.
    func host(for config: HostConfig) -> String? {
      entry?.config == config ? entry?.host : nil
    }
  }

  /// Concurrent callers share one dial (#34): two dials at once used to
  /// replace each other's client and fail the command running on the first.
  private let dials = SingleFlight<HostConfig, Connected>()

  private struct Connected: Sendable {
    let client: SSHClient
    let host: String
  }

  /// Returns a live client for `config`, dialing if needed.
  func client(for config: HostConfig) async throws -> SSHClient {
    guard config.isComplete else { throw RemoteConnectionError.notConfigured }
    if let client, client.isConnected, connectedConfig == config {
      return client
    }
    let stale = client
    client = nil
    connectedConfig = nil
    connectedHost = nil
    let preferred = lastConnected.host(for: config)
    let connected = try await dials.run(config) {
      try? await stale?.close()
      return try await Self.connect(config, preferring: preferred)
    }
    client = connected.client
    connectedConfig = config
    connectedHost = connected.host
    lastConnected.record(connected.host, for: config)
    return connected.client
  }

  /// Fork (activity log): the leading words of a command line, up to the
  /// first option, so a log never holds the text typed into a tab.
  static func commandSummary(_ command: String) -> String {
    command.split(separator: " ").prefix(6).prefix { !$0.hasPrefix("'-") && !$0.hasPrefix("-") }
      .joined(separator: " ")
  }

  /// Fork (remote hardening): how long one address gets before the next is
  /// dialed alongside it (#141).
  static let dialStagger: Duration = .seconds(1)

  /// Dials the candidate addresses staggered and keeps the first that
  /// authenticates (#141): an unreachable primary costs `dialStagger`, not the
  /// 10 s connect timeout.
  private static func connect(_ config: HostConfig, preferring lastConnected: String?) async throws -> Connected {
    let identity = try SSHIdentity.loadOrCreate()
    let started = ContinuousClock.now
    let (host, client) = try await raceDials(
      hosts: config.candidateHosts(preferring: lastConnected),
      // The primary's error is the meaningful one away from home.
      errorOrder: config.candidateHosts,
      dial: { host in try await loggedDial(host: host, config: config, identity: identity) },
      close: { loser in try? await loser.close() }
    )
    let elapsed = started.duration(to: .now)
    DiagnosticsStore.log("ssh", "connected to \(host) in \(elapsed)")
    DiagnosticsStore.event("connect", outcome: .ok, duration: elapsed, attributes: ["host": host])
    return Connected(client: client, host: host)
  }

  private static func loggedDial(host: String, config: HostConfig, identity: SSHIdentity) async throws -> SSHClient {
    let started = ContinuousClock.now
    DiagnosticsStore.log(
      "ssh", "dialing \(host):\(config.port) as \(config.username) (\(identity.kind.rawValue) key)")
    do {
      return try await dial(host: host, config: config, identity: identity)
    } catch SSHClientError.allAuthenticationOptionsFailed {
      DiagnosticsStore.log("ssh", "\(host) rejected this device's key", level: .error)
      DiagnosticsStore.event("connect", outcome: .failed, message: "key rejected", attributes: ["host": host])
      // Also what sshd's StrictModes produces when the home folder or ~/.ssh is
      // writable by others: the key is listed but sshd won't read the file.
      throw RemoteConnectionError.authenticationRejected
    } catch {
      // The other address won, or the connect was abandoned: not a failure.
      // A key mismatch is logged even then: it can no longer fail the connect
      // that the other address already completed, but it must not go unseen.
      guard !Task.isCancelled || error is HostKeyMismatch else { throw error }
      let elapsed = started.duration(to: .now)
      DiagnosticsStore.log("ssh", "\(host) failed after \(elapsed): \(String(describing: error))", level: .warning)
      DiagnosticsStore.event(
        "connect", outcome: .failed, duration: elapsed, message: String(describing: error), attributes: ["host": host])
      throw error
    }
  }

  private enum DialEvent<Connection: Sendable>: Sendable {
    case connected(Int, Connection)
    case failed(Int, any Error)
    case staggerElapsed(Int)
  }

  /// Dials `hosts` in order, starting the next one when the one before it has
  /// run for `stagger` or has failed as unreachable. The first dial to connect
  /// wins; the others are cancelled, and closed if they connect anyway. A
  /// failure that isn't "unreachable" (`shouldTryNextHost`) ends the race with
  /// that error, so a key mismatch or a rejected key reported while the race
  /// runs is never hidden by the other address. Once an address has won, a
  /// later failure of a losing dial can't fail the connect (waiting for it
  /// would bring back the 10 s); the dialer logs it. When every address is
  /// unreachable, throws the error of the first host in `errorOrder`.
  static func raceDials<Connection: Sendable>(
    hosts: [String],
    errorOrder: [String],
    stagger: Duration = dialStagger,
    clock: any Clock<Duration> = ContinuousClock(),
    dial: @escaping @Sendable (String) async throws -> Connection,
    close: @escaping @Sendable (Connection) async -> Void
  ) async throws -> (host: String, connection: Connection) {
    guard !hosts.isEmpty else { throw RemoteConnectionError.notConfigured }
    let (events, continuation) = AsyncStream.makeStream(of: DialEvent<Connection>.self)
    var dials: [Task<Connection, any Error>] = []
    var timer: Task<Void, Never>?
    var errors: [String: any Error] = [:]

    func startNext() {
      let index = dials.count
      let host = hosts[index]
      dials.append(
        Task {
          do {
            let connection = try await dial(host)
            continuation.yield(.connected(index, connection))
            return connection
          } catch {
            continuation.yield(.failed(index, error))
            throw error
          }
        })
      timer?.cancel()
      timer = nil
      guard index + 1 < hosts.count else { return }
      timer = Task {
        guard (try? await clock.sleep(for: stagger)) != nil else { return }
        continuation.yield(.staggerElapsed(index + 1))
      }
    }

    // Losers aren't awaited: a dial may not notice cancellation until its own
    // connect timeout, and the winner shouldn't wait for that.
    func finish(keeping winner: Int?) {
      timer?.cancel()
      continuation.finish()
      for (index, task) in dials.enumerated() where index != winner {
        task.cancel()
        Task {
          if let connection = try? await task.value { await close(connection) }
        }
      }
    }

    startNext()
    for await event in events {
      switch event {
      case .connected(let index, let connection):
        finish(keeping: index)
        return (hosts[index], connection)
      case .failed(let index, let error):
        guard shouldTryNextHost(after: error) else {
          finish(keeping: nil)
          throw error
        }
        errors[hosts[index]] = error
        if dials.count < hosts.count {
          startNext()
        } else if errors.count == hosts.count {
          finish(keeping: nil)
          throw errorOrder.lazy.compactMap { errors[$0] }.first ?? error
        }
      case .staggerElapsed(let index):
        if index == dials.count { startNext() }
      }
    }
    // The stream only ends early when this task is cancelled.
    finish(keeping: nil)
    throw CancellationError()
  }

  /// Whether a failed dial should move on to the next address: only when the
  /// address couldn't be reached (DNS, timeout, refused, no route).
  static func shouldTryNextHost(after error: any Error) -> Bool {
    switch error {
    case is CancellationError, is HostKeyMismatch, is RemoteConnectionError: false
    case SSHClientError.allAuthenticationOptionsFailed: false
    default: true
    }
  }

  private static func dial(host: String, config: HostConfig, identity: SSHIdentity) async throws -> SSHClient {
    try await SSHClient.connect(
      host: host,
      port: config.port,
      authenticationMethod: .custom(
        IdentityAuthenticationDelegate(
          username: config.username.trimmingCharacters(in: .whitespaces),
          privateKey: identity.privateKey
        )
      ),
      hostKeyValidator: .custom(PinningHostKeyValidator(pinKey: config.pinKey(for: host))),
      reconnect: .never,
      connectTimeout: .seconds(10)
    )
  }

  /// Fork (remote hardening): how long `run` waits before closing the channel.
  /// Above the CLI's bounded reads (10 s + 5 s grace) so their own "did not
  /// answer" exit arrives first; one-shot writes return well inside it.
  static let commandDeadline: Duration = .seconds(30)

  /// Runs a shell command line on the Mac and returns stdout. A non-zero exit
  /// throws with the command's stderr, which carries the CLI's error message.
  /// Fork (remote hardening): past `deadline` the exec channel is closed, so
  /// sshd hangs up the CLI instead of leaving it waiting on the Mac (#102).
  func run(_ command: String, config: HostConfig, deadline: Duration = commandDeadline) async throws -> Data {
    let client = try await client(for: config)
    let work = Task { try await Self.exec(command, on: client) }
    let timer = Task {
      try await Task.sleep(for: deadline)
      work.cancel()
    }
    defer { timer.cancel() }
    let output = try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
    if output.cancelled {
      // Cancelled from outside (a newer poll replaced this one): not a timeout.
      try Task.checkCancellation()
      let seconds = Int(deadline.components.seconds)
      DiagnosticsStore.log(
        "ssh", "command timed out after \(seconds) s: \(Self.commandSummary(command))", level: .warning)
      throw RemoteConnectionError.timedOut(seconds: seconds)
    }
    if let failure = output.exitCode {
      // The command words only: arguments can carry a typed prompt.
      DiagnosticsStore.log("ssh", "command exited \(failure): \(Self.commandSummary(command))", level: .warning)
      let message = String(decoding: output.stderr, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "Error: ", with: "")
      throw RemoteConnectionError.commandFailed(exitCode: failure, message: message)
    }
    return output.stdout
  }

  private struct ExecOutput: Sendable {
    var stdout = Data()
    var stderr = Data()
    var exitCode: Int?
    /// The read stopped because the task was cancelled (deadline or caller).
    var cancelled = false
  }

  /// One exec channel. `withExec` closes the channel when the body returns,
  /// including when cancellation ends the read early. When the command ran to
  /// the end, sshd has usually closed the channel already, so that close
  /// throws `ChannelError.alreadyClosed`: the output is complete by then, so
  /// it is not a failure.
  private static func exec(_ command: String, on client: SSHClient) async throws -> ExecOutput {
    var output = ExecOutput()
    var finishedReading = false
    do {
      try await runExec(command, on: client, into: &output, finishedReading: &finishedReading)
    } catch ChannelError.alreadyClosed where finishedReading {
      // The command's own close beat ours; see above.
    }
    return output
  }

  private static func runExec(
    _ command: String, on client: SSHClient, into output: inout ExecOutput, finishedReading: inout Bool
  ) async throws {
    try await client.withExec(command) { inbound, _ in
      do {
        for try await chunk in inbound {
          switch chunk {
          case .stdout(let buffer): output.stdout.append(contentsOf: buffer.readableBytesView)
          case .stderr(let buffer): output.stderr.append(contentsOf: buffer.readableBytesView)
          }
        }
      } catch let error as SSHClient.CommandFailed {
        output.exitCode = error.exitCode
      }
      output.cancelled = Task.isCancelled
      finishedReading = true
    }
  }

  /// Runs a long-lived command and yields its stdout a line at a time, as it
  /// arrives. Ends when the command exits (throwing on a non-zero exit) or the
  /// connection drops; stops reading when the consumer stops.
  nonisolated func lines(_ command: String, config: HostConfig) -> AsyncThrowingStream<String, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          let client = try await self.client(for: config)
          let streams = try await client.executeCommandPair(command)
          var buffer = Data()
          for try await chunk in streams.stdout {
            buffer.append(contentsOf: chunk.readableBytesView)
            while let newline = buffer.firstIndex(of: 0x0A) {
              continuation.yield(String(decoding: buffer[..<newline], as: UTF8.self))
              buffer.removeSubrange(...newline)
            }
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  func disconnect() async {
    await dials.cancel()
    try? await client?.close()
    client = nil
    connectedConfig = nil
    connectedHost = nil
  }
}
