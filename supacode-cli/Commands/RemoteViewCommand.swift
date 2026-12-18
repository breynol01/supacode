import ArgumentParser
import Foundation

/// Fork (remote pager): prints the structured view a tab's process published
/// (`RemoteViewDescriptor` in SupacodeRemoteKit), e.g. the `/side` panel.
///
/// Read straight from disk in this CLI process; the app is not involved.
extension RemoteCommand {
  struct View: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "view",
      abstract: "Print the structured view a tab publishes, as JSON.",
      discussion: """
        A process in a tab publishes a view by writing \
        ~/.supacode/remote-views/<surface>.json as {"kind", "source"}; this \
        prints the source file.
        """
    )

    /// Mirrors `RemoteViewDescriptor.directory`.
    static let directory = ".supacode/remote-views"

    @Option(name: .long, help: "Surface (content) UUID of the tab.")
    var surface: String

    func validate() throws {
      guard UUID(uuidString: surface) != nil else { throw ValidationError("--surface must be a UUID.") }
    }

    func run() throws {
      let directory = FileManager.default.homeDirectoryForCurrentUser.appending(path: Self.directory)
      // The publisher names the file after $SUPACODE_SURFACE_ID, whose case we
      // don't control.
      let candidates = [surface, surface.uppercased(), surface.lowercased()]
      guard
        let data = candidates.lazy.compactMap({ try? Data(contentsOf: directory.appending(path: "\($0).json")) })
          .first,
        let descriptor = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let source = descriptor["source"] as? String
      else {
        throw SocketClient.Error.responseError("That tab doesn't publish a view.")
      }
      guard let contents = FileManager.default.contents(atPath: source) else {
        throw SocketClient.Error.responseError("The tab's view isn't available yet.")
      }
      FileHandle.standardOutput.write(contents)
      FileHandle.standardOutput.write(Data("\n".utf8))
    }
  }
}

extension RemoteCommand {
  /// Fork (shared Claude panel): the sidebar mod's snapshot for the Claude Code
  /// session in a tab, read from `~/.claude/sidebar/<session>.json`. The Mac
  /// inspector and the phone both draw it (`SidePanelFeature`), so neither
  /// needs a viewer pane to publish it. Prints nothing when the tab runs no
  /// session or the mod hasn't written anything yet.
  struct Panel: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "panel",
      abstract: "Print the Claude Code sidebar panel for a tab's session, as JSON."
    )

    @Option(name: .long, help: "Surface (content) UUID of the tab running Claude Code.")
    var surface: String

    func validate() throws {
      guard UUID(uuidString: surface) != nil else { throw ValidationError("--surface must be a UUID.") }
    }

    func run() throws {
      guard let session = ClaudeSessionFinder.session(surfaceID: surface) else { return }
      let file = ClaudeSessionFinder.claudeDirectory.appending(path: "sidebar/\(session.sessionID).json")
      guard let contents = FileManager.default.contents(atPath: file.path), !contents.isEmpty else { return }
      FileHandle.standardOutput.write(contents)
      FileHandle.standardOutput.write(Data("\n".utf8))
    }
  }
}
