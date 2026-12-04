import Dependencies
import Foundation
import Sharing
import SupacodeRemoteKit

/// Launch modes for the XCUITest suites (`supacode-iosUITests`).
///
/// - `fakeArgument`: the app talks to an in-memory `FakeMac` instead of SSH,
///   so UI tests are deterministic and never touch the real Mac.
/// - `uiTestArgument`: real SSH (the live smoke test), but skips the
///   notification-permission prompt that would block the UI.
enum UITestMode {
  static let fakeArgument = "-supacode-uitest-fake"
  static let uiTestArgument = "-supacode-uitest"

  static var isFake: Bool {
    #if DEBUG
      ProcessInfo.processInfo.arguments.contains(fakeArgument)
    #else
      false
    #endif
  }

  /// The push-routing UI test needs the notification permission prompt.
  static let pushArgument = "-supacode-uitest-push"

  static var isUITest: Bool {
    isFake || ProcessInfo.processInfo.arguments.contains(uiTestArgument)
  }

  /// UI tests skip the permission prompt (it would block them) unless they test pushes.
  static var skipsNotificationPrompt: Bool {
    isUITest && !ProcessInfo.processInfo.arguments.contains(pushArgument)
  }

  /// Installs fake dependencies before anything reads them.
  static func prepareIfNeeded() {
    #if DEBUG
      guard isFake else { return }
      let mac = FakeMac()
      prepareDependencies {
        $0.defaultFileStorage = .inMemory
        $0.remoteClient = .fake(mac)
      }
      @Shared(.hostConfig) var host
      $host.withLock {
        $0.hostname = "fake-mac.local"
        $0.username = "tester"
      }
    #endif
  }
}

#if DEBUG
  /// An in-memory Mac for UI tests: a snapshot plus just enough of the CLI's
  /// command surface (`RemoteCommandBuilder`) to mutate it.
  actor FakeMac {
    static let repositoryID = "%2Ffake%2Fdemo-repo%2F"

    private var repositories: [RemoteRepository]

    init() {
      repositories = [
        RemoteRepository(
          id: Self.repositoryID,
          name: "demo-repo",
          path: "/fake/demo-repo/",
          remoteHost: nil,
          isGitRepository: true,
          worktrees: [
            Self.worktree(name: "main", status: .main, tabs: [Self.tab(id: "T-MAIN", title: "zsh")]),
            // Listed before feature-x so the Active section's urgency order is visible.
            Self.worktree(
              name: "working-y",
              status: .unpinned,
              tabs: [
                Self.tab(id: "T-SHELL", title: "shell"),
                Self.tab(
                  id: "T-BUSY",
                  title: "Busy Agent",
                  agents: [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .busy)]
                ),
              ]
            ),
            Self.worktree(
              name: "feature-x",
              status: .unpinned,
              tabs: [
                Self.tab(
                  id: "T-AGENT",
                  title: "Claude Code",
                  agents: [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .awaitingInput)]
                )
              ]
            ),
          ]
        )
      ]
    }

    func snapshot() -> RemoteSnapshot {
      RemoteSnapshot(hostName: "Fake Mac", generatedAt: .now, repositories: repositories)
    }

    /// Mirrors the CLI's stdout: new IDs for creates, empty otherwise.
    func run(_ command: String) throws -> String {
      let words = Array(Self.shellWords(command).dropFirst())  // drop the CLI path
      func value(_ flag: String) -> String? {
        words.firstIndex(of: flag).flatMap { words.indices.contains($0 + 1) ? words[$0 + 1] : nil }
      }
      switch Array(words.prefix(2)) {
      case ["repo", "worktree-new"]:
        let name = value("--branch") ?? "random-name"
        let tabID = "T-\(name.uppercased())"
        let worktree = Self.worktree(name: name, status: .unpinned, tabs: [Self.tab(id: tabID, title: "\(name) 1")])
        mutate(repositoryID: value("-r") ?? Self.repositoryID) { $0.worktrees.append(worktree) }
        return worktree.id
      case ["tab", "new"]:
        let tabID = value("--id") ?? UUID().uuidString
        let title = value("-i") ?? "Terminal"
        mutateWorktree(value("-w")) { $0.tabs.append(Self.tab(id: tabID, title: title)) }
        return tabID
      case ["tab", "send"]:
        // Echo what was sent into the tab title so the UI test can see it.
        let text = value("-i") ?? ""
        mutateWorktree(value("-w")) { worktree in
          guard let index = worktree.tabs.firstIndex(where: { $0.id == value("-t") }) else { return }
          worktree.tabs[index].title = "sent: \(text)"
        }
        return ""
      case ["worktree", "archive"]:
        mutateWorktree(value("-w")) { $0.status = .archived }
        return ""
      default:
        return ""
      }
    }

    private func mutate(repositoryID: String, _ body: (inout RemoteRepository) -> Void) {
      guard let index = repositories.firstIndex(where: { $0.id == repositoryID }) else { return }
      body(&repositories[index])
    }

    private func mutateWorktree(_ worktreeID: String?, _ body: (inout RemoteWorktree) -> Void) {
      for repositoryIndex in repositories.indices {
        if let index = repositories[repositoryIndex].worktrees.firstIndex(where: { $0.id == worktreeID }) {
          body(&repositories[repositoryIndex].worktrees[index])
        }
      }
    }

    private static func worktree(name: String, status: RemoteWorktree.Status, tabs: [RemoteTab]) -> RemoteWorktree {
      RemoteWorktree(
        id: "%2Ffake%2Fdemo-repo%2F\(name)%2F",
        name: name,
        detail: "/fake/demo-repo/\(name)",
        status: status,
        isFocused: false,
        isMissing: false,
        agents: tabs.flatMap(\.agents),
        isWorking: tabs.flatMap(\.agents).contains { $0.activity == .busy || $0.activity == .compacting },
        hasError: false,
        backgroundCommands: [],
        tabs: tabs
      )
    }

    private static func tab(id: String, title: String, agents: [RemoteAgent] = []) -> RemoteTab {
      RemoteTab(id: id, title: title, kind: .terminal, isFocused: false, surfaceID: id, agents: agents)
    }

    /// Splits a POSIX command line as `RemoteCommandBuilder` quotes it:
    /// single-quoted words, with `'\''` for an embedded quote.
    static func shellWords(_ line: String) -> [String] {
      var words: [String] = []
      var current = ""
      var inWord = false
      var quoted = false
      var iterator = line.makeIterator()
      while let character = iterator.next() {
        if quoted {
          if character == "'" { quoted = false } else { current.append(character) }
        } else if character == "'" {
          quoted = true
          inWord = true
        } else if character == "\\" {
          if let next = iterator.next() { current.append(next) }
          inWord = true
        } else if character == " " {
          if inWord { words.append(current) }
          current = ""
          inWord = false
        } else {
          current.append(character)
          inWord = true
        }
      }
      if inWord { words.append(current) }
      return words
    }
  }

  extension RemoteClient {
    static func fake(_ mac: FakeMac) -> Self {
      RemoteClient(
        snapshot: { _ in await mac.snapshot() },
        run: { command, _ in try await mac.run(command) },
        disconnect: {}
      )
    }
  }
#endif
