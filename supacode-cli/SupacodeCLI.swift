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
      TabCommand.self,
      SurfaceCommand.self,
      BrowserCommand.self,  // Fork (agent browser access)
      MCPCommand.self,  // Fork (agent browser access)
      RepoCommand.self,
      SettingsCommand.self,
      SocketCommand.self,
      RemoteCommand.self,
    ],
    defaultSubcommand: OpenCommand.self
  )
}
