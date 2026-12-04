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

  /// Returns a live client for `config`, dialing if needed.
  func client(for config: HostConfig) async throws -> SSHClient {
    guard config.isComplete else { throw RemoteConnectionError.notConfigured }
    if let client, client.isConnected, connectedConfig == config {
      return client
    }
    try? await client?.close()
    client = nil
    let identity = try SSHIdentity.loadOrCreate()
    let newClient: SSHClient
    do {
      newClient = try await Self.dial(config: config, identity: identity)
    } catch SSHClientError.allAuthenticationOptionsFailed {
      // Also what sshd's StrictModes produces when the home folder or ~/.ssh is
      // writable by others: the key is listed but sshd won't read the file.
      throw RemoteConnectionError.authenticationRejected
    }
    client = newClient
    connectedConfig = config
    return newClient
  }

  private static func dial(config: HostConfig, identity: SSHIdentity) async throws -> SSHClient {
    try await SSHClient.connect(
      host: config.hostname.trimmingCharacters(in: .whitespaces),
      port: config.port,
      authenticationMethod: .custom(
        IdentityAuthenticationDelegate(
          username: config.username.trimmingCharacters(in: .whitespaces),
          privateKey: identity.privateKey
        )
      ),
      hostKeyValidator: .custom(PinningHostKeyValidator(pinKey: config.pinKey)),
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
      let message = String(decoding: stderr, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "Error: ", with: "")
      throw RemoteConnectionError.commandFailed(exitCode: failure, message: message)
    }
    return stdout
  }

  func disconnect() async {
    try? await client?.close()
    client = nil
    connectedConfig = nil
  }
}
