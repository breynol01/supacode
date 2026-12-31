import ArgumentParser
import Foundation

/// Fork (shared Claude panel): shows, hides or toggles a worktree's inspector
/// pane. It never selects the worktree or takes focus: it applies only when
/// that worktree is already the selected one, so an agent in a background
/// worktree can't pull the window to itself. The Claude Code sidebar mod uses
/// it for `/side` and to open the Claude pane when a plan or "Your move" item
/// appears.
nonisolated enum CLIInspectorPane: String, CaseIterable, ExpressibleByArgument {
  case git
  case files
  case notifications
  case claude
  case langgraph  // Fork (LangGraph runs)
}

struct InspectorCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "inspector",
    abstract: "Show, hide or toggle a worktree's inspector pane.",
    subcommands: [Show.self, Hide.self, Toggle.self, Panes.self]
  )

  struct Target: ParsableArguments {
    @Argument(help: "Pane: \(CLIInspectorPane.allCases.map(\.rawValue).joined(separator: ", ")).")
    var pane: CLIInspectorPane

    @Option(name: [.short, .long], help: "Worktree ID. Defaults to the focused worktree.")
    var worktree: String?

    @Option(help: "LangGraph run to open (its lgviz run id). langgraph pane only.")
    var run: String?

    @OptionGroup var timeoutOption: TimeoutOption

    func dispatch(mode: String) throws {
      let wID = try IDResolvers.resolveFocusedWorktreeID(worktree, timeoutSeconds: timeoutOption.timeout)
      try Dispatcher.dispatch(
        deeplinkURL: DeeplinkURLBuilder.inspector(worktreeID: wID, pane: pane.rawValue, mode: mode, run: run),
        timeoutSeconds: timeoutOption.timeout
      )
    }
  }

  struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show a pane (no-op if it already shows).")
    @OptionGroup var target: Target
    func run() throws { try target.dispatch(mode: "show") }
  }

  struct Hide: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Hide a pane (no-op if it isn't showing).")
    @OptionGroup var target: Target
    func run() throws { try target.dispatch(mode: "hide") }
  }

  struct Toggle: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show a pane, or hide it if it shows.")
    @OptionGroup var target: Target
    func run() throws { try target.dispatch(mode: "toggle") }
  }

  /// Lets a script check for support without touching the app.
  struct Panes: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List the inspector panes this build has.")
    func run() throws {
      print(CLIInspectorPane.allCases.map(\.rawValue).joined(separator: "\n"))
    }
  }
}
