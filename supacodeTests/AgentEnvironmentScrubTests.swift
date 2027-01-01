import Testing

@testable import supacode

struct AgentEnvironmentScrubTests {
  @Test func removesWhatAParentAgentSessionLeaks() {
    let leaked = [
      "CLAUDECODE", "CLAUDE_PID", "CLAUDE_EFFORT", "AI_AGENT",
      "CLAUDE_CODE_DISABLE_TERMINAL_TITLE", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT",
      "CLAUDE_CODE_SESSION_ID", "CLAUDE_AGENT_SDK_VERSION", "CLAUDE_PREVIEW_PORT",
    ]
    let environment = Dictionary(uniqueKeysWithValues: leaked.map { ($0, "1") })

    #expect(AgentEnvironmentScrub.keysToScrub(in: environment) == leaked.sorted())
  }

  @Test func keepsEverythingElse() {
    let environment = [
      "PATH": "/usr/bin", "HOME": "/Users/me", "SSH_AUTH_SOCK": "/tmp/agent.sock",
      "SUPACODE_SURFACE_ID": "x", "CLAUDE_CONFIG_DIR": "/Users/me/.claude", "CLAUDECODE_EXTRA": "1",
      "ANTHROPIC_API_KEY": "k",
    ]

    #expect(AgentEnvironmentScrub.keysToScrub(in: environment).isEmpty)
  }
}
