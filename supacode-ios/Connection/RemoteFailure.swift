@preconcurrency import Citadel
import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOSSH

/// Fork (remote hardening): why a call to the Mac failed, in the terms that
/// decide what to do next (#103). The log used to carry only
/// `localizedDescription`, which for NIOSSH's struct errors is the useless
/// "NIOSSHError error 1", so a hung Mac app looked like a network fault.
enum RemoteFailure: Equatable, Sendable {
  case notConfigured
  /// The Mac's address couldn't be reached: asleep, off Tailscale, DNS.
  case networkUnreachable
  /// sshd refused this device: key not authorized, or the host key changed.
  case sshRejected(String)
  /// The SSH session or channel broke after connecting.
  case channelFailed
  /// SSH worked but the Supacode app didn't answer the CLI (exit 75, or the
  /// command outlived its deadline).
  case macAppNotAnswering
  /// The command ran and reported an error of its own.
  case commandError(String)

  /// `supacode` exits with this when the app accepts the socket but never
  /// answers (`EX_TEMPFAIL`). Mirrors `SocketClient.appNotAnsweringExitCode`.
  static let appNotAnsweringExitCode = 75

  init(_ error: any Error) {
    switch error {
    case let error as RemoteConnectionError:
      switch error {
      case .notConfigured: self = .notConfigured
      case .authenticationRejected: self = .sshRejected(error.localizedDescription)
      case .commandFailed(Self.appNotAnsweringExitCode, _), .timedOut: self = .macAppNotAnswering
      case .dialsSuspended, .channelOpenRejected: self = .channelFailed
      case .commandFailed, .unsupportedMac: self = .commandError(error.localizedDescription)
      }
    case SSHClientError.allAuthenticationOptionsFailed:
      self = .sshRejected(RemoteConnectionError.authenticationRejected.localizedDescription)
    case let error as HostKeyMismatch:
      self = .sshRejected(error.localizedDescription)
    case is NIOSSHError, is CitadelError, is ChannelError:
      self = .channelFailed
    case is DecodingError:
      self = .commandError("The Mac sent a snapshot this app couldn't read. Update Supacode Remote.")
    default:
      // Dial failures (`NIOConnectionError`, `IOError`, timeouts) are the ones
      // `RemoteConnection` would move to the next address for.
      self = RemoteConnection.shouldTryNextHost(after: error) ? .networkUnreachable : .commandError(error.localizedDescription)
    }
  }

  /// Telemetry name for the activity log and breadcrumbs.
  var kind: String {
    switch self {
    case .notConfigured: "not_configured"
    case .networkUnreachable: "network_unreachable"
    case .sshRejected: "ssh_rejected"
    case .channelFailed: "channel_failed"
    case .macAppNotAnswering: "mac_app_not_answering"
    case .commandError: "command_error"
    }
  }

  /// What the phone shows.
  var message: String {
    switch self {
    case .notConfigured: RemoteConnectionError.notConfigured.localizedDescription
    case .networkUnreachable: "Can't reach your Mac. Check that it's awake and on the same Tailscale network."
    case .sshRejected(let message): message
    case .channelFailed: "The SSH connection to your Mac dropped. Retrying."
    case .macAppNotAnswering: "Your Mac is reachable, but the Supacode app isn't answering."
    case .commandError(let message): message
    }
  }

  /// SSH reached the Mac, so `supacode remote diagnostics upload` (which
  /// writes files and never needs the app) can still run (#104).
  var reachedMac: Bool {
    switch self {
    case .macAppNotAnswering, .commandError: true
    case .notConfigured, .networkUnreachable, .sshRejected, .channelFailed: false
    }
  }
}
