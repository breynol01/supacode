import Darwin
import Foundation

/// Drops the variables a parent agent session leaks when it launches the app
/// (an agent running `open -a supacode`). Ghostty hands the app's environment
/// to every tab, and `CLAUDE_CODE_DISABLE_TERMINAL_TITLE` alone makes a new
/// `claude` skip its OSC 7501 probe, so it never reports presence. Ghostty's
/// `env =` config can override a key but not unset an inherited one.
nonisolated enum AgentEnvironmentScrub {
  static let leaked: (names: Set<String>, prefixes: [String]) = (
    names: ["CLAUDECODE", "CLAUDE_PID", "CLAUDE_EFFORT", "AI_AGENT"],
    prefixes: ["CLAUDE_CODE_", "CLAUDE_AGENT_SDK_", "CLAUDE_PREVIEW_"]
  )

  static func keysToScrub(in environment: [String: String]) -> [String] {
    environment.keys
      .filter { key in leaked.names.contains(key) || leaked.prefixes.contains(where: key.hasPrefix) }
      .sorted()
  }

  /// Must run before `ghostty_init`, which is the first reader of the environment.
  static func scrubProcessEnvironment() {
    for key in keysToScrub(in: ProcessInfo.processInfo.environment) {
      unsetenv(key)
    }
  }
}
