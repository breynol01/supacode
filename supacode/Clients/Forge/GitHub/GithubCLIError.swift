import Foundation

nonisolated enum GithubCLIError: LocalizedError, Equatable {
  case unavailable
  case outdated
  case gatewayTimeout
  case offline
  case commandFailed(String)

  var errorDescription: String? {
    switch self {
    case .unavailable:
      return "GitHub CLI is unavailable"
    case .outdated:
      return "GitHub CLI is outdated. Update to the latest version."
    case .gatewayTimeout:
      return "GitHub returned a gateway timeout (HTTP 504)."
    case .offline:
      return "GitHub is unreachable. Check your network connection."
    case .commandFailed(let message):
      return message
    }
  }

  /// `gh` reports a dead network as plain text on stderr, never as an exit code of its own.
  static func isConnectionFailure(stderr: String) -> Bool {
    let lowered = stderr.lowercased()
    return ["error connecting to", "dial tcp", "no such host", "network is unreachable"]
      .contains { lowered.contains($0) }
  }
}
