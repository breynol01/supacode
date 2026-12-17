import ArgumentParser
import Foundation

/// Fork (LangGraph runs): hands the LangSmith API key to the running app, which
/// checks it against LangSmith and stores it in the Keychain itself. The app
/// owns the item, so macOS never asks it for access. The key comes in on
/// stdin, never as an argument, so it stays out of `ps` and shell history.
struct LangSmithCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "langsmith",
    abstract: "Configure LangSmith for the LangGraph runs pane.",
    subcommands: [SetKey.self, ForgetKey.self]
  )

  /// Mirrors `LangSmithQuery` in the app.
  enum Query {
    static let setKey = "langSmithSetKey"
    static let key = "key"
  }

  struct SetKey: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "set-key",
      abstract: "Store a LangSmith API key, read from stdin.",
      discussion: "Example: pbpaste | supacode langsmith set-key"
    )

    @OptionGroup var timeoutOption: TimeoutOption

    func run() throws {
      let input = FileHandle.standardInput.readDataToEndOfFile()
      let key = (String(bytes: input, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty else { throw ValidationError("No key on stdin.") }
      _ = try QueryDispatcher.commandQuery(
        resource: Query.setKey, params: [Query.key: key], timeoutSeconds: timeoutOption.timeout)
      print("LangSmith key stored.")
    }
  }

  struct ForgetKey: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "forget-key", abstract: "Remove the stored LangSmith API key.")

    @OptionGroup var timeoutOption: TimeoutOption

    func run() throws {
      _ = try QueryDispatcher.commandQuery(
        resource: Query.setKey, params: [Query.key: ""], timeoutSeconds: timeoutOption.timeout)
      print("LangSmith key removed.")
    }
  }
}
