import ArgumentParser
import Foundation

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

  /// Fork (remote hardening): ArgumentParser's own `main`, except that an app
  /// that never answered exits 75 instead of 1, so the iOS app can tell it from
  /// a command error (#103).
  static func main() {
    do {
      var command = try parseAsRoot()
      try command.run()
    } catch let error as SocketClient.Error {
      guard case .appNotAnswering = error else { exit(withError: error) }
      FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
      Foundation.exit(SocketClient.Error.appNotAnsweringExitCode)
    } catch let error as CommandStepTimeout {
      // Fork (#113): a CLI step that outran `--timeout` is the same outage to the phone.
      FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
      Foundation.exit(SocketClient.Error.appNotAnsweringExitCode)
    } catch {
      exit(withError: error)
    }
  }
}
