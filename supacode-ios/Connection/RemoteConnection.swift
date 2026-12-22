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
    let connected = try await dials.run(config, staleAfter: Self.dialStaleAfter(config)) {
      try? await stale?.close()
      return try await Self.connect(config)
    }
    client = connected.client
    connectedConfig = config
    connectedHost = connected.host
    return connected.client
  }

  /// Fork (activity log): the leading words of a command line, up to the
  /// first option, so a log never holds the text typed into a tab.
  static func commandSummary(_ command: String) -> String {
    command.split(separator: " ").prefix(6).prefix { !$0.hasPrefix("'-") && !$0.hasPrefix("-") }
      .joined(separator: " ")
  }

  static let connectTimeout: Duration = .seconds(10)

  /// Citadel 0.12.1 gives the handshake and login their own fixed 10 s after
  /// the TCP connect, so one address can honestly take both.
  static let loginTimeout: Duration = .seconds(10)

  /// The longest one address can take while the app is running.
  static let dialTimeout: Duration = connectTimeout + loginTimeout

  /// How long a dial can legitimately be in flight: every candidate address
  /// timing out, plus a margin. Past it the app was suspended mid-dial (#116).
  static func dialStaleAfter(_ config: HostConfig) -> Duration {
    dialTimeout * max(config.candidateHosts.count, 1) + .seconds(2)
  }

  /// A dial can't take longer than its timeouts unless iOS suspended the app
  /// under it; such a time is tagged so the digest keeps it out of the connect
  /// latency (#116).
  static func connectAttributes(host: String, elapsed: Duration) -> [String: String] {
    var attributes = ["host": host]
    if elapsed > dialTimeout + .seconds(2) {
      attributes[ActivityDigest.spannedBackgroundAttribute] = "true"
    }
    return attributes
  }

  /// What the address loop needs from outside, so tests can stand in for SSH.
  nonisolated struct Dialer<Client: Sendable>: Sendable {
    var dial: @Sendable (_ host: String) async throws -> Client
    var close: @Sendable (Client) async -> Void
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var record: ActivityRecorder = .liveValue
  }

  private static func connect(_ config: HostConfig) async throws -> Connected {
    let identity = try SSHIdentity.loadOrCreate()
    let dialer = Dialer<SSHClient>(
      dial: { host in
        DiagnosticsStore.log(
          "ssh", "dialing \(host):\(config.port) as \(config.username) (\(identity.kind.rawValue) key)")
        return try await dial(host: host, config: config, identity: identity)
      },
      close: { try? await $0.close() }
    )
    let connected = try await connect(hosts: config.candidateHosts, using: dialer)
    return Connected(client: connected.client, host: connected.host)
  }

  /// Tries each candidate address in order.
  static func connect<Client: Sendable>(
    hosts: [String], using dialer: Dialer<Client>
  ) async throws -> (client: Client, host: String) {
    var primaryError: (any Error)?
    for host in hosts {
      let started = dialer.now()
      do {
        let newClient = try await dialer.dial(host)
        let elapsed = started.duration(to: dialer.now())
        guard !Task.isCancelled else {
          // Abandoned (backgrounded or stale): nobody holds this client.
          await dialer.close(newClient)
          throw CancellationError()
        }
        DiagnosticsStore.log("ssh", "connected to \(host) in \(elapsed)")
        dialer.record(
          "connect", outcome: .ok, duration: elapsed, attributes: connectAttributes(host: host, elapsed: elapsed))
        return (newClient, host)
      } catch SSHClientError.allAuthenticationOptionsFailed {
        DiagnosticsStore.log("ssh", "\(host) rejected this device's key", level: .error)
        dialer.record("connect", outcome: .failed, message: "key rejected", attributes: ["host": host])
        // Also what sshd's StrictModes produces when the home folder or ~/.ssh is
        // writable by others: the key is listed but sshd won't read the file.
        throw RemoteConnectionError.authenticationRejected
      } catch {
        // The Mac answered and refused (pin mismatch, cancelled): say so, don't
        // quietly try another address.
        let elapsed = started.duration(to: dialer.now())
        guard !Task.isCancelled else {
          // An abandoned dial's late error is neither a failure nor a reason
          // to try the next address.
          DiagnosticsStore.log("ssh", "abandoned dial to \(host) ended after \(elapsed)")
          throw CancellationError()
        }
        DiagnosticsStore.log("ssh", "\(host) failed after \(elapsed): \(String(describing: error))", level: .warning)
        dialer.record(
          "connect", outcome: .failed, duration: elapsed, message: String(describing: error),
          attributes: connectAttributes(host: host, elapsed: elapsed))
        guard shouldTryNextHost(after: error) else { throw error }
        primaryError = primaryError ?? error
      }
    }
    // The primary's error is the meaningful one away from home.
    throw primaryError ?? RemoteConnectionError.notConfigured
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
      connectTimeout: .seconds(connectTimeout.components.seconds)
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
