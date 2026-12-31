import ConcurrencyExtras
import Dependencies
import Foundation
import Sharing
import SupacodeFeatures
import SupacodeRemoteKit

/// Launch modes for the XCUITest suites (`supacode-iosUITests`).
///
/// - `fakeArgument`: the app talks to an in-memory `FakeMac` instead of SSH,
///   so UI tests are deterministic and never touch the real Mac.
/// - `uiTestArgument`: real SSH (the live smoke test), but skips the
///   notification-permission prompt that would block the UI.
enum UITestMode {
  static let fakeArgument = "-supacode-uitest-fake"
  /// With `fakeArgument`: the fake Mac predates `RemoteSnapshot.sidebar`
  /// (protocol revision 1), so the companion uses its legacy layout.
  static let fakeLegacyArgument = "-supacode-uitest-fake-v1"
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

  /// Fork (remote voice): what the fake microphone hears, base64-encoded.
  static var speech: String? {
    UserDefaults.standard.string(forKey: "supacode-uitest-speech64")
      .flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) }
  }
  /// Fork (remote voice): the fake Mac refuses the prompt's upload.
  static let uploadFailsArgument = "-supacode-uitest-upload-fails"

  /// Debug only: `-supacode-open-surface <surfaceID>` opens that tab's terminal
  /// at launch, as a push tap would. Lets a simulator run reach a live terminal
  /// without tapping: `xcrun simctl launch booted <bundle-id> -supacode-open-surface <id>`.
  static var openSurfaceID: String? {
    #if DEBUG
      UserDefaults.standard.string(forKey: "supacode-open-surface")
    #else
      nil
    #endif
  }

  /// Installs fake dependencies before anything reads them.
  static func prepareIfNeeded() {
    #if DEBUG
      if isUITest, !isFake, speech != nil {
        // The live voice test: a scripted microphone, the real Mac.
        prepareDependencies { $0.speechClient = .fake }
      }
      guard isFake else { return }
      let mac = FakeMac(sendsSidebar: !ProcessInfo.processInfo.arguments.contains(fakeLegacyArgument))
      prepareDependencies {
        $0.defaultFileStorage = .inMemory
        $0.remoteClient = .fake(mac)
        $0.langSmithClient = .fake
        $0.speechClient = .fake  // Fork (remote voice)
        $0.voiceSessionClient = .fake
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
  /// Fork (remote voice): hears `UITestMode.speech`, then waits for Stop.
  extension SpeechClient {
    static var fake: SpeechClient {
      let events = LockIsolated<AsyncThrowingStream<Event, any Error>.Continuation?>(nil)
      let words = UITestMode.speech ?? ""
      return SpeechClient(
        listen: { _ in
          AsyncThrowingStream { continuation in
            events.setValue(continuation)
            continuation.yield(.listening)
            if !words.isEmpty { continuation.yield(.partial(words)) }
          }
        },
        stop: {
          if !words.isEmpty { events.value?.yield(.final(words)) }
          events.value?.finish()
        })
    }
  }

  extension VoiceSessionClient {
    /// Keeps the draft in memory.
    static var fake: VoiceSessionClient {
      let draft = LockIsolated<VoiceDraft?>(nil)
      var client = testValue
      client.draft = { draft.value }
      client.saveDraft = { draft.setValue($0) }
      return client
    }
  }

  /// An in-memory Mac for UI tests: a snapshot plus just enough of the CLI's
  /// command surface (`RemoteCommandBuilder`) to mutate it.
  actor FakeMac {
    static let repositoryID = "%2Ffake%2Fdemo-repo%2F"

    private var repositories: [RemoteRepository]
    /// Revision 2: the snapshot carries the Mac's sidebar presentation.
    private let sendsSidebar: Bool
    /// Your move items ticked by `/done <id>` typed into T-AGENT.
    private var doneHumans: Set<String> = []
    /// Claude sessions by surface ID, for `remote claude` / `remote input`.
    private var chats: [String: FakeChat] = [
      "T-AGENT": FakeChat(
        lines: [
          FakeChat.user("Pick a color for the theme"),
          FakeChat.toolUse(
            id: "Q1", name: "AskUserQuestion",
            input: [
              "questions": .array([
                .object([
                  "question": .string("Which color?"),
                  "options": .array([
                    .object(["label": .string("Red"), "description": .string("Pro: bold; Con: loud")]),
                    .object(["label": .string("Blue"), "description": .string("Pro: calm; Con: common")]),
                  ]),
                ])
              ])
            ]),
        ],
        modeIndex: 0,
        isBusy: false,
        question: ("Which color?", ["Red", "Blue"])
      ),
      "T-BUSY": FakeChat(
        lines: [
          FakeChat.user("Run the tests"),
          FakeChat.assistant("Running them now."),
          FakeChat.toolUse(id: "B1", name: "Bash", input: ["command": .string("make test")]),
        ],
        modeIndex: 1,
        isBusy: true,
        question: nil
      ),
    ]

    /// Fork (remote send): files `supacode remote send` put in a tab's outbox.
    private let attachments: [String: [RemoteAttachment]] = [
      "T-BUSY": [
        RemoteAttachment(
          id: "1-ab", name: "grid.png", caption: "Grid screenshot", mime: "image/png",
          bytes: FakeMac.photo.count, createdAt: "2026-12-05T20:00:10.000Z", previewBytes: FakeMac.photo.count)
      ]
    ]

    /// A 1x1 PNG, served as both the original and the preview.
    static let photo =
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")
      ?? Data()

    init(sendsSidebar: Bool = true) {
      self.sendsSidebar = sendsSidebar
      repositories = [
        RemoteRepository(
          id: Self.repositoryID,
          name: "demo-repo",
          path: "/fake/demo-repo/",
          remoteHost: nil,
          isGitRepository: true,
          worktrees: [
            Self.worktree(name: "main", status: .main, tabs: [Self.tab(id: "T-MAIN", title: "zsh")]),
            // Pinned, with the Mac-only badges the sidebar presentation carries.
            Self.worktree(name: "pinned-p", status: .pinned, tabs: [Self.tab(id: "T-PIN", title: "notes")]),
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
                ),
                // The /side panel, which publishes a native view (revision 3).
                Self.tab(id: "T-SIDE", title: "side", view: .claudeSidebar),
              ]
            ),
            // Two Claude tabs: a tap can't guess which, so it opens the tab list.
            Self.worktree(
              name: "two-agents",
              status: .unpinned,
              tabs: [
                Self.tab(
                  id: "T-DUO-1", title: "Claude One",
                  agents: [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .idle)]),
                Self.tab(
                  id: "T-DUO-2", title: "Claude Two",
                  agents: [RemoteAgent(agent: "claude", displayName: "Claude Code", activity: .idle)]),
              ]
            ),
          ]
        )
      ]
    }

    func snapshot() -> RemoteSnapshot {
      guard sendsSidebar else {
        return RemoteSnapshot(
          protocolRevision: nil, hostName: "Fake Mac", generatedAt: .now, repositories: repositories)
      }
      return RemoteSnapshot(hostName: "Fake Mac", generatedAt: .now, repositories: repositories, sidebar: sidebar())
    }

    /// A small stand-in for the Mac's `sidebarPresentation()`: Pinned, then
    /// Active by name (as the Mac orders it), then each repository's rest.
    private func sidebar() -> SidebarPresentation {
      var rows: [String: SidebarRowPresentation] = [:]
      var pinned: [String] = []
      var active: [String] = []
      var sections: [SidebarPresentation.Section] = []
      var repositorySections: [SidebarPresentation.Section] = []
      for repository in repositories {
        var rest: [String] = []
        var hoistedPinned = 0
        var hoistedActive = 0
        for worktree in repository.worktrees where worktree.status != .archived {
          let isPinned = worktree.status == .pinned
          let isActive = !isPinned && worktree.status != .main && !worktree.agents.isEmpty
          var row = RemoteSidebarLayout.legacyRow(worktree, repository: repository, inHighlight: isPinned || isActive)
          if worktree.name == "pinned-p" {
            row.pullRequest = .init(text: "#42", review: .approved)
            row.pullRequestIcon = .open
            row.context = .init(percent: 72)
            row.unreadCount = 2
          }
          rows[row.id] = row
          if isPinned {
            pinned.append(row.id)
            hoistedPinned += 1
          } else if isActive {
            active.append(row.id)
            hoistedActive += 1
          } else {
            rest.append(row.id)
          }
        }
        repositorySections.append(
          .repository(
            .init(
              id: repository.id, title: repository.name, tint: nil, hostLabel: nil,
              isGitRepository: repository.isGitRepository, rowIDs: rest,
              hoistedPinnedCount: hoistedPinned, hoistedActiveCount: hoistedActive
            )
          )
        )
      }
      active.sort { (rows[$0]?.title.lowercased() ?? "") < (rows[$1]?.title.lowercased() ?? "") }
      if !pinned.isEmpty { sections.append(.pinned(rowIDs: pinned)) }
      if !active.isEmpty { sections.append(.active(rowIDs: active)) }
      return SidebarPresentation(sections: sections + repositorySections, rows: rows)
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
          // No `-t` means the focused tab, as the CLI resolves it: the first here.
          let index =
            value("-t").map { tabID in worktree.tabs.firstIndex { $0.id == tabID } } ?? worktree.tabs.indices.first
          guard let index else { return }
          worktree.tabs[index].title = "sent: \(text)"
        }
        return ""
      // Fork (remote voice): the prompt; only its path is typed.
      case ["remote", "upload"]:
        guard !ProcessInfo.processInfo.arguments.contains(UITestMode.uploadFailsArgument) else {
          throw FakeMacError.noUpload
        }
        return "/fake/inbox/\(value("--name") ?? "")"
      case ["remote", "claude"]:
        guard let surface = value("--surface"), let chat = chats[surface] else { return "{}" }
        let since = value("--since").flatMap(Int.init) ?? 0
        let response = ClaudeSessionResponse(
          sessionID: "fake-session-\(surface)",
          status: chat.isBusy ? "busy" : "idle",
          offset: chat.lines.count,
          lines: Array(chat.lines.dropFirst(min(since, chat.lines.count))),
          screen: chat.screen,
          attachments: attachments[surface]
        )
        return String(decoding: (try? JSONEncoder().encode(response)) ?? Data(), as: UTF8.self)
      case ["remote", "outbox"]:
        guard let offset = value("--offset").flatMap(Int.init), let length = value("--length").flatMap(Int.init),
          offset < Self.photo.count
        else { return "" }
        return Self.photo[offset..<min(offset + length, Self.photo.count)].base64EncodedString()
      // Fork (shared Claude panel): the panel of the Claude session in a tab.
      case ["remote", "panel"]:
        guard value("--surface") == "T-AGENT" else { return "" }
        var panel = Self.sidePanel
        panel.humans = panel.humans?.map { human in
          var human = human
          if doneHumans.contains(human.id) { human.status = "done" }
          return human
        }
        return String(decoding: (try? JSONEncoder().encode(panel)) ?? Data(), as: UTF8.self)
      case ["remote", "view"]:
        guard value("--surface") == "T-SIDE" else { throw FakeMacError.noView }
        return String(decoding: (try? JSONEncoder().encode(Self.sidePanel)) ?? Data(), as: UTF8.self)
      case ["remote", "input"]:
        guard let surface = value("--surface"), var chat = chats[surface] else { return "" }
        if let text = value("--text"), text.hasPrefix("/done ") {
          doneHumans.insert(String(text.dropFirst("/done ".count)))
        } else if let text = value("--text") {
          chat.lines.append(FakeChat.user(text))
          chat.lines.append(FakeChat.assistant("Echo: \(text)"))
        } else if let key = value("--key") {
          switch key {
          case "esc":
            chat.isBusy = false
            chat.lines.append(FakeChat.user("[Request interrupted by user]"))
          case "shift-tab":
            chat.modeIndex = (chat.modeIndex + 1) % FakeChat.modes.count
          default:
            if let number = Int(key), let question = chat.question, question.options.indices.contains(number - 1) {
              chat.lines.append(FakeChat.assistant("You picked \(question.options[number - 1])"))
              chat.question = nil
            }
          }
        }
        chats[surface] = chat
        return ""
      case ["worktree", "archive"]:
        mutateWorktree(value("-w")) { $0.status = .archived }
        return ""
      case ["worktree", "unarchive"]:
        mutateWorktree(value("-w")) { $0.status = .unpinned }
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

    private static func tab(
      id: String, title: String, agents: [RemoteAgent] = [], view: RemoteTabView? = nil
    ) -> RemoteTab {
      RemoteTab(id: id, title: title, kind: .terminal, isFocused: false, surfaceID: id, agents: agents, view: view)
    }

    enum FakeMacError: LocalizedError {
      case noView
      case noUpload
      var errorDescription: String? {
        switch self {
        case .noView: "That tab doesn't publish a view."
        case .noUpload: "The fake Mac refused the upload."
        }
      }
    }

    /// What the /side panel of feature-x publishes.
    static let sidePanel = SidePanel(
      sessionId: "fake-session",
      cwd: "/fake/demo-repo/feature-x",
      plan: SidePanel.Plan(title: "Theme colors", text: "# Theme colors\n- [ ] Pick one", status: "approved"),
      tasks: [
        SidePanel.TaskItem(id: "1", title: "Pick a color", status: "in_progress", activeForm: "Picking a color"),
        SidePanel.TaskItem(id: "2", title: "Apply it", status: "pending"),
      ],
      files: [SidePanel.File(path: "/fake/demo-repo/feature-x/Theme.swift", added: 12, removed: 3)],
      humans: [
        SidePanel.HumanTask(id: "h1", title: "Check the phone", detail: "Pass: colors match", status: "pending")
      ],
      context: SidePanel.Context(tokens: 90_000, window: 200_000, percent: 45),
      jira: [
        SidePanel.JiraIssue(
          key: "REL-74", url: "https://alternativepartners.atlassian.net/browse/REL-74",
          summary: "Theme colors on the phone", status: "In Progress", statusCategory: "indeterminate",
          priority: "High", due: "2026-12-20", assignee: "Sam Lee", source: "prompt")
      ],
      drafts: [
        SidePanel.EmailDraft(
          id: "r-12", threadId: "ff", account: "sam@example.com", to: "paula@example.com",
          subject: "Re: Theme colors", snippet: "Hi Paula, the new colors are in.",
          url:
            "https://mail.google.com/mail/?authuser=sam%40example.com#all?compose=thread-f:255%2Bmsg-a:r-12",
          status: "draft"),
        SidePanel.EmailDraft(
          id: "r-7", account: "sam@example.com", to: "dev@example.com", subject: "Release notes",
          status: "sent", sentAt: Date.now.timeIntervalSince1970 * 1000 - 120_000),
      ]
    )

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

  /// One fake Claude Code session: transcript lines plus what its screen shows.
  struct FakeChat {
    static let modes = [
      "manual mode on · ? for shortcuts", "accept edits on (shift+tab to cycle)", "plan mode on (shift+tab to cycle)",
      "bypass permissions on (shift+tab to cycle)",
    ]

    var lines: [ClaudeTranscriptLine]
    var modeIndex: Int
    var isBusy: Bool
    var question: (text: String, options: [String])?

    var screen: [String] {
      var screen = ["Claude Code"]
      if let question {
        screen.append(question.text)
        for (index, option) in question.options.enumerated() {
          screen.append("\(index == 0 ? "❯ " : "  ")\(index + 1). \(option)")
        }
        screen.append("Enter to select · ↑/↓ to navigate · Esc to cancel")
      }
      // Long on purpose: the status line must truncate beside Stop (#95).
      if isBusy {
        screen.append("✻ Reticulating splines across every worktree… (1m 42s · ↓ 12.4k tokens · esc to interrupt)")
      }
      screen.append("────────")
      screen.append("  ⏵⏵ \(Self.modes[modeIndex])")
      return screen
    }

    nonisolated(unsafe) private static var counter = 0
    private static func nextID() -> String {
      counter += 1
      return "fake-\(counter)"
    }

    static func user(_ text: String) -> ClaudeTranscriptLine {
      ClaudeTranscriptLine(type: "user", uuid: nextID(), message: .init(role: "user", content: .text(text)))
    }

    static func assistant(_ text: String) -> ClaudeTranscriptLine {
      let id = nextID()
      return ClaudeTranscriptLine(
        type: "assistant", uuid: id,
        message: .init(
          id: id, role: "assistant", model: "claude-opus-5-5", content: .blocks([.init(type: "text", text: text)])))
    }

    static func toolUse(id: String, name: String, input: [String: JSONValue]) -> ClaudeTranscriptLine {
      ClaudeTranscriptLine(
        type: "assistant", uuid: nextID(),
        message: .init(
          id: nextID(), role: "assistant", model: "claude-opus-5-5",
          content: .blocks([.init(type: "tool_use", id: id, name: name, input: .object(input))])))
    }
  }

  /// Fork (LangGraph runs): one live run with a registered topology, so UI
  /// tests can open the graph without LangSmith.
  extension LangSmithClient {
    static var fake: Self {
      let start = Date().addingTimeInterval(-90)
      let project = LangSmithProject(id: "p-demo", name: "demo-agent", tenantID: "t1", lastRunStartTime: start)
      func run(
        _ id: String, node: String?, status: LangSmithRunStatus, from: TimeInterval, to: TimeInterval?,
        model: String? = nil
      )
        -> LangSmithRun
      {
        LangSmithRun(
          id: id, traceID: "trace-1", projectID: project.id, name: node ?? "devops_loop",
          runType: model == nil ? "chain" : "llm", status: status, startTime: start.addingTimeInterval(from),
          endTime: to.map { start.addingTimeInterval($0) }, parentRunIDs: node == nil ? [] : ["trace-1"],
          metadata: LangSmithRunMetadata(
            langgraphNode: node, graphName: "devops_loop", graphHash: "h-fake", modelName: model),
          totalTokens: model == nil ? nil : 1200)
      }
      let root = run("trace-1", node: nil, status: .pending, from: 0, to: nil)
      var llm = run("llm-1", node: "pr_scanner", status: .success, from: 2, to: 10, model: "claude-sonnet-5-5")
      llm.name = "claude:pr_scanner"
      let runs = [
        root,
        run("n-1", node: "pr_scanner", status: .success, from: 1, to: 12),
        llm,
        run("n-2", node: "issue_scanner", status: .pending, from: 12, to: nil),
      ]
      let topology = LangGraphTopology(
        nodes: ["__start__", "pr_scanner", "issue_scanner", "issue_router", "__end__"].map { .init(id: $0) },
        edges: [
          .init(source: "__start__", target: "pr_scanner"), .init(source: "pr_scanner", target: "issue_scanner"),
          .init(source: "issue_scanner", target: "issue_router"),
          .init(source: "issue_router", target: "__end__", conditional: true),
        ])
      return LangSmithClient(
        hasAPIKey: { true },
        saveAPIKey: { _ in },
        projects: { [project] },
        recentRoots: { _, _, _ in [root] },
        traceRuns: { _, _ in runs },
        topology: { _ in topology },
        findRoot: { _, _ in root }
      )
    }
  }

  extension RemoteClient {
    static func fake(_ mac: FakeMac) -> Self {
      RemoteClient(
        snapshot: { _ in await mac.snapshot() },
        run: { command, _ in try await mac.run(command) },
        disconnect: {},
        runInBackground: { command, _ in try await mac.run(command) },
        snapshotInBackground: { _ in await mac.snapshot() }
      )
    }
  }
#endif
