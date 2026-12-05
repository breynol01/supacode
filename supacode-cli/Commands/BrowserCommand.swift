import ArgumentParser
import Foundation

/// Fork (agent browser access): read and drive the browser panes of the
/// worktree this terminal belongs to. Design: `docs/design/agent-browser-access.md`.
struct BrowserCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "browser",
    abstract: "Read and drive the browser panes in this terminal's worktree.",
    discussion: """
      Every command is scoped to one worktree: the one this terminal runs in, \
      or the one passed with -w. `supacode mcp` serves the same operations to \
      agents as MCP tools.
      """,
    subcommands: [
      List.self,
      Info.self,
      Text.self,
      Snapshot.self,
      Navigate.self,
      Screenshot.self,
      Eval.self,
    ]
  )
}

/// The worktree and pane a browser command acts on.
struct BrowserTargetOptions: ParsableArguments {
  @Option(name: [.short, .long], help: "Worktree ID. Defaults to this terminal's worktree.")
  var worktree: String?

  @Option(
    name: [.customShort("p"), .customLong("pane")],
    help: "Browser pane ID from `browser list`. Optional when the worktree has one browser pane.")
  var pane: String?

  @OptionGroup var timeoutOption: TimeoutOption

  func request(_ query: String, extra: [String: String] = [:]) throws -> [String: String] {
    try BrowserClient.request(
      query, worktree: worktree, pane: pane, extra: extra, timeoutSeconds: timeoutOption.timeout)
  }
}

extension BrowserCommand {
  struct List: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List browser panes as <id>, <url> and <title>, tab-separated.")

    @Option(name: [.short, .long], help: "Worktree ID. Defaults to this terminal's worktree.")
    var worktree: String?

    @OptionGroup var timeoutOption: TimeoutOption

    func run() throws {
      let rows = try BrowserClient.list(worktree: worktree, timeoutSeconds: timeoutOption.timeout)
      for row in rows {
        let columns = [row["id"] ?? "", row["url"] ?? "", row["title"] ?? ""]
        let line = columns.map(ListFormatting.sanitizeColumn).joined(separator: "\t")
        print(ListFormatting.line(line, focused: !(row["focused"] ?? "").isEmpty))
      }
    }
  }

  struct Info: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print a browser pane's URL and title.")

    @OptionGroup var target: BrowserTargetOptions

    func run() throws {
      let payload = try target.request(BrowserClient.Query.info)
      print("id: \(payload["id"] ?? "")")
      print("url: \(payload["url"] ?? "")")
      print("title: \(payload["title"] ?? "")")
      print("loading: \((payload["loading"] ?? "").isEmpty ? "no" : "yes")")
    }
  }

  struct Text: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print the page's visible text.")

    @OptionGroup var target: BrowserTargetOptions

    func run() throws {
      print(try target.request(BrowserClient.Query.text)["text"] ?? "")
    }
  }

  struct Snapshot: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Print an outline of the page's headings, links, buttons and form fields.")

    @OptionGroup var target: BrowserTargetOptions

    func run() throws {
      print(try target.request(BrowserClient.Query.snapshot)["snapshot"] ?? "")
    }
  }

  struct Navigate: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Load a URL in the pane, wait for the page, and print where it landed.")

    @Argument(help: "The URL to load.")
    var url: String

    @OptionGroup var target: BrowserTargetOptions

    func run() throws {
      let payload = try target.request(BrowserClient.Query.navigate, extra: [BrowserClient.Param.url: url])
      print(payload["url"] ?? "")
    }
  }

  struct Screenshot: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Save a PNG of the pane's visible page and print the file path.")

    @Option(name: [.short, .long], help: "Where to write the PNG. Defaults to a new file in the temp directory.")
    var output: String?

    @OptionGroup var target: BrowserTargetOptions

    func run() throws {
      let payload = try target.request(BrowserClient.Query.screenshot)
      let path = output ?? NSTemporaryDirectory() + "supacode-browser-\(UUID().uuidString).png"
      try BrowserClient.writeScreenshot(payload, to: path)
      print(path)
    }
  }

  struct Eval: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Run JavaScript in the page and print the result as JSON.",
      discussion: """
        The script is the body of an async function, so `return` the value you \
        want: `supacode browser eval 'return document.title'`. Off by default; \
        enable it once with `defaults write app.supabit.supacode \
        browserAutomationAllowEvaluate -bool true`.
        """
    )

    @Argument(help: "JavaScript function body.")
    var script: String

    @OptionGroup var target: BrowserTargetOptions

    func run() throws {
      let payload = try target.request(BrowserClient.Query.evaluate, extra: [BrowserClient.Param.script: script])
      print(payload["result"] ?? "null")
    }
  }
}
