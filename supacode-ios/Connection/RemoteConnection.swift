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
    let connected = try await dials.run(config) {
      try? await stale?.close()
      return try await Self.connect(config)
    }
    client = connected.client
    connectedConfig = config
    connectedHost = connected.host
    return connected.client
  }

  /// Tries each candidate address in order.
  private static func connect(_ config: HostConfig) async throws -> Connected {
    let identity = try SSHIdentity.loadOrCreate()
    var primaryError: (any Error)?
    for host in config.candidateHosts {
      let started = ContinuousClock.now
      DiagnosticsStore.log(
        "ssh", "dialing \(host):\(config.port) as \(config.username) (\(identity.kind.rawValue) key)")
      do {
        let newClient = try await dial(host: host, config: config, identity: identity)
        DiagnosticsStore.log("ssh", "connected to \(host) in \(started.duration(to: .now))")
        return Connected(client: newClient, host: host)
      } catch SSHClientError.allAuthenticationOptionsFailed {
        DiagnosticsStore.log("ssh", "\(host) rejected this device's key")
        // Also what sshd's StrictModes produces when the home folder or ~/.ssh is
        // writable by others: the key is listed but sshd won't read the file.
        throw RemoteConnectionError.authenticationRejected
      } catch {
        // The Mac answered and refused (pin mismatch, cancelled): say so, don't
        // quietly try another address.
        DiagnosticsStore.log("ssh", "\(host) failed after \(started.duration(to: .now)): \(String(describing: error))")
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
      connectTimeout: .seconds(10)
    )
  }

  /// Runs a shell command line on the Mac and returns stdout. A non-zero exit
  /// throws with the command's stderr, which carries the CLI's error message.
  func run(_ command: String, config: HostConfig) async throws -> Data {
    let client = try await client(for: config)
    let streams = try await client.executeCommandPair(command)
    var stdout = Data()
    var stderr = Data()
    var failure: Int?
    do {
      for try await chunk in streams.stdout {
        stdout.append(contentsOf: chunk.readableBytesView)
      }
    } catch let error as SSHClient.CommandFailed {
      failure = error.exitCode
    }
    do {
      for try await chunk in streams.stderr {
        stderr.append(contentsOf: chunk.readableBytesView)
      }
    } catch let error as SSHClient.CommandFailed {
      failure = failure ?? error.exitCode
    }
    if let failure {
      DiagnosticsStore.log("ssh", "command exited \(failure): \(command.prefix(120))")
      let message = String(decoding: stderr, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "Error: ", with: "")
      throw RemoteConnectionError.commandFailed(exitCode: failure, message: message)
    }
    return stdout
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
