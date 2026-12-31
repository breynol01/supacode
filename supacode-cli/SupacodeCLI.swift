import ArgumentParser

@main
struct SupacodeCLI: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "supacode",
    abstract: "Control Supacode from the command line.",
    subcommands: [
      OpenCommand.self,
      WorktreeCommand.self,
      PaneCommand.self,
      InspectorCommand.self,  // Fork (shared Claude panel)
      LangSmithCommand.self,  // Fork (LangGraph runs)
      TabCommand.self,
      SurfaceCommand.self,
      BrowserCommand.self,  // Fork (agent browser access)
      MCPCommand.self,  // Fork (agent browser access)
      RepoCommand.self,
      SettingsCommand.self,
      SocketCommand.self,
      RemoteCommand.self,
      LogsCommand.self,  // Fork (activity log)
    ],
    defaultSubcommand: OpenCommand.self
  )
}
