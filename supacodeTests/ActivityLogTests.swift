import ComposableArchitecture
import Dependencies
import Foundation
import SupacodeRemoteKit
import SupacodeSettingsShared
import Testing

@testable import supacode

/// Fork (activity log): the writer, the digest, and the events reducers record.
struct ActivityLogWriterTests {
  private static func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "activity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private static func date(_ text: String) -> Date {
    (try? Date(text, strategy: .iso8601)) ?? .distantPast
  }

  @Test func writesOneJSONLinePerEventInTheEventsUTCDay() throws {
    let directory = try Self.directory()
    let writer = ActivityLogWriter(directory: directory, source: "mac")
    writer.record(
      ActivityEvent(
        timestamp: Self.date("2026-12-16T23:59:00Z"), source: "ignored", event: "worktree_created", outcome: .ok,
        durationMs: 120, attributes: ["kind": "random"]))
    writer.record(ActivityEvent(timestamp: Self.date("2026-12-17T00:01:00Z"), source: "x", event: "app_quit"))
    writer.flush()

    #expect(writer.files().map(\.lastPathComponent) == ["activity-2026-12-16.jsonl", "activity-2026-12-17.jsonl"])
    let text = try String(contentsOf: directory.appending(path: "activity-2026-12-16.jsonl"), encoding: .utf8)
    #expect(
      text
        == #"{"attrs":{"kind":"random"},"duration_ms":120,"event":"worktree_created","level":"info","#
        + #""outcome":"ok","source":"mac","ts":"2026-12-16T23:59:00.000Z"}"# + "\n")
    let events = ActivityEvent.parse(lines: Data(text.utf8))
    #expect(events.first?.source == "mac")
    #expect(events.first?.durationMs == 120)
  }

  @Test func prunesDaysPastRetention() throws {
    let directory = try Self.directory()
    for day in ["2026-11-01", "2026-12-02", "2026-12-03"] {
      try Data().write(to: directory.appending(path: ActivityLogWriter.fileName(forDay: day)))
    }
    try Data().write(to: directory.appending(path: "notes.txt"))
    let writer = ActivityLogWriter(directory: directory, source: "mac", retentionDays: 14)
    writer.record(ActivityEvent(timestamp: Self.date("2026-12-16T10:00:00Z"), source: "mac", event: "app_quit"))
    writer.flush()

    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    #expect(
      names == ["activity-2026-12-02.jsonl", "activity-2026-12-03.jsonl", "activity-2026-12-16.jsonl", "notes.txt"])
  }

  @Test func dropsABurstOfRepeatsAndNotesHowMany() throws {
    let directory = try Self.directory()
    let writer = ActivityLogWriter(directory: directory, source: "mac", burstLimit: 3)
    let start = Self.date("2026-12-16T10:00:00Z")
    for second in 0..<10 {
      writer.record(.log(.error, category: "Git", message: "boom", source: "mac", timestamp: start + Double(second)))
    }
    writer.record(.log(.error, category: "Git", message: "boom", source: "mac", timestamp: start + 90))
    writer.flush()

    let events = writer.files().flatMap { ActivityEvent.parse(lines: (try? Data(contentsOf: $0)) ?? Data()) }
    #expect(events.filter { $0.message == "boom" }.count == 4)
    #expect(events.contains { $0.category == "activity" && $0.message == "dropped 7 repeats of log: boom" })
  }

  @Test func propertiesFillTheirFieldsAndCapLongText() {
    let event = ActivityEvent.fromProperties(
      "worktree_created",
      properties: ["outcome": "failed", "duration_ms": 42, "message": String(repeating: "x", count: 1000), "kind": 3],
      source: "mac")
    #expect(event.outcome == .failed)
    #expect(event.level == .warning)
    #expect(event.durationMs == 42)
    #expect(event.attributes == ["kind": "3"])
    #expect(event.message?.count == ActivityEvent.maxMessageLength + 1)
  }

  @Test func activityLogIsOffInTestsUnlessADirectoryIsGiven() throws {
    #expect(ActivityLog.shared == nil)
    #expect(ActivityLog.makeShared(environment: ["XCTestConfigurationFilePath": "x"]) == nil)
    let directory = try Self.directory()
    let writer = ActivityLog.makeShared(environment: ["SUPACODE_ACTIVITY_LOG_DIR": directory.path])
    #expect(writer?.directory.standardizedFileURL.path == directory.standardizedFileURL.path)
  }
}

struct ActivityDigestTests {
  private static let now = (try? Date("2026-12-16T12:00:00Z", strategy: .iso8601)) ?? .distantPast
  private static let window = DateInterval(start: now.addingTimeInterval(-86_400), end: now)

  private static func at(_ hoursAgo: Double, seconds: Double = 0) -> Date {
    now.addingTimeInterval(-hoursAgo * 3_600 + seconds)
  }

  private static func event(
    _ name: String, _ time: Date, source: String = "mac", outcome: ActivityEvent.Outcome? = nil,
    durationMs: Int? = nil, attributes: [String: String] = [:]
  ) -> ActivityEvent {
    ActivityEvent(
      timestamp: time, source: source, event: name, outcome: outcome, durationMs: durationMs,
      attributes: attributes)
  }

  @Test func masksIdsPathsAndNumbersIntoOneSignature() {
    let first = ActivityEvent.log(
      .error, category: "Git", message: "worktree 3F2504E0-4F89-11D3-9A0C-0305E82C3301 at /Users/me/x failed in 12 s",
      source: "mac")
    let second = ActivityEvent.log(
      .error, category: "Git", message: "worktree 9A0C0305-4F89-11D3-9A0C-0305E82C3301 at /tmp/y failed in 3 s",
      source: "mac")
    #expect(ActivityDigest.signature(of: first) == "[Git] worktree <id> at <path> failed in <n> s")
    #expect(ActivityDigest.signature(of: first) == ActivityDigest.signature(of: second))
    #expect(ActivityDigest.id(of: "abc") == ActivityDigest.id(of: "abc"))
    #expect(ActivityDigest.id(of: "abc").count == 8)
  }

  @Test func pointersCollapseIntoOneSignature() {
    let first = ActivityEvent.log(
      .warning, category: "View", message: "released <NSView: 0x707b44bd0> twice", source: "mac",
      timestamp: Self.at(2))
    let second = ActivityEvent.log(
      .warning, category: "View", message: "released <NSView: 0x7FAB01c2e> twice", source: "mac",
      timestamp: Self.at(1))
    #expect(ActivityDigest.signature(of: first) == "[View] released <NSView: <ptr>> twice")
    #expect(ActivityDigest.signature(of: first) == ActivityDigest.signature(of: second))
  }

  @Test func nsErrorsThatDifferOnlyInPointersAreOneProblem() {
    let prefix =
      "Unable to read repository settings for /Users/me/repo: Error Domain=NSCocoaErrorDomain Code=260 "
      + "\"The file doesn’t exist.\" UserInfo={NSFilePath=/Users/me/repo/supacode.json, NSUnderlyingError="
    let suffix = " {Error Domain=NSPOSIXErrorDomain Code=2 \"No such file or directory\"}}"
    let first = ActivityEvent.log(
      .warning, category: "Settings", message: prefix + "0x707b44bd0" + suffix, source: "mac", timestamp: Self.at(2))
    let second = ActivityEvent.log(
      .warning, category: "Settings", message: prefix + "0x7FAB01c2e" + suffix, source: "mac", timestamp: Self.at(1))
    let signature = ActivityDigest.signature(of: first)

    #expect(
      signature
        == "[Settings] Unable to read repository settings for <path>: "
        + "Error Domain=NSCocoaErrorDomain Code=260 \"…\" <userinfo>")
    #expect(signature == ActivityDigest.signature(of: second))
    #expect(ActivityDigest.id(of: signature) == ActivityDigest.id(of: ActivityDigest.signature(of: second)))

    let digest = ActivityDigest(events: [first, second], reports: [], window: Self.window)
    #expect(digest.problems.count == 1)
    #expect(digest.problems.first?.count == 2)
  }

  @Test func userInfoCutOffByTheMessageCapKeepsTheSignature() {
    let prefix = "Unable to read: Error Domain=NSCocoaErrorDomain Code=260 \"Missing.\" UserInfo={NSFilePath="
    let whole = ActivityEvent.log(
      .warning, category: "Settings", message: prefix + "/x, NSUnderlyingError=0x707b44bd0 {Error Code=2}}",
      source: "mac")
    let capped = ActivityEvent.log(
      .warning, category: "Settings",
      message: prefix + "/" + String(repeating: "a", count: ActivityEvent.maxMessageLength) + ", NSDebug=0xab1",
      source: "mac")
    #expect(capped.message?.hasSuffix("…") == true)
    #expect(ActivityDigest.signature(of: whole) == ActivityDigest.signature(of: capped))
    #expect(ActivityDigest.signature(of: whole).hasSuffix("Code=260 \"…\" <userinfo>"))
  }

  nonisolated private static let posixLoginShell =
    "/bin/zsh -l -c __supacode_login_argv=(\"$@\"); set --; [ -f ~/.zshrc ] && . ~/.zshrc >/dev/null 2>&1; "
    + "exec \"${__supacode_login_argv[@]}\""

  private static func refreshFailure(
    repositoryID: String, stderr: String, loginShell: String = posixLoginShell
  ) -> ActivityEvent {
    let query =
      "query($owner: String!, $repo: String!) { repository(owner: $owner, name: $repo) { "
      + String(repeating: "pullRequests(first: 5) { nodes { number title } } ", count: 20) + "} }"
    let command =
      "\(loginShell) -- /opt/homebrew/bin/gh api graphql --hostname github.com "
      + "-f query=\(query) -f owner=me -f repo=app"
    let shellError = ShellClientError(command: command, stdout: "", stderr: stderr, exitCode: 1)
    let error: any Error = GithubCLIError.commandFailed(shellError.errorDescription ?? "")
    return ActivityEvent.log(
      .error, category: "Repositories", message: "Pull request refresh failed for \(repositoryID): \(error)",
      source: "mac")
  }

  @Test func longCommandFailuresKeepStderrAndShareOneSignature() {
    let stderr = "error connecting to api.github.com\ncheck your internet connection"
    let short = Self.refreshFailure(repositoryID: "/Users/me/app/", stderr: stderr)
    let long = Self.refreshFailure(repositoryID: "/Users/me/Client Work/a-much-longer-name/", stderr: stderr)
    #expect(ActivityDigest.signature(of: short) == ActivityDigest.signature(of: long))
    #expect(ActivityDigest.signature(of: short).contains("<path>: commandFailed: Command failed: gh api graphql"))
    for event in [short, long] {
      let message = event.message ?? ""
      #expect(message.contains("Command failed: gh api graphql; stderr: error connecting to api.github.com"))
      #expect(message.contains("check your internet connection"))
      #expect(!message.contains("pullRequests"))
      #expect(!message.contains("__supacode_login_argv"))
      #expect(message.count <= ActivityEvent.maxMessageLength + 1)
    }
  }

  @Test func commandFailuresWithoutStderrOrAProgramPath() {
    let silent = Self.refreshFailure(repositoryID: "/Users/me/app/", stderr: "")
    #expect(
      silent.message == "Pull request refresh failed for /Users/me/app/: commandFailed: Command failed: gh api graphql")
    let plain = ActivityEvent.log(.error, category: "Git", message: "fetch failed", source: "mac")
    #expect(plain.message == "fetch failed")
    let prose = ActivityEvent.log(.error, category: "Git", message: "Command failed: could not start", source: "mac")
    #expect(prose.message == "Command failed: could not start")
    let direct = ActivityEvent.log(
      .error, category: "Git",
      message: "Command failed: /usr/bin/git -C /tmp/x fetch origin\nstderr:\nfatal: no remote", source: "mac")
    #expect(direct.message == "Command failed: git; stderr: fatal: no remote")
  }

  @Test func fishWrappedCommandFailuresAreShortenedAndStderrIsLimited() {
    let fish = "/opt/homebrew/bin/fish -l -c source ~/.config/fish/config.fish; exec $argv"
    let event = Self.refreshFailure(
      repositoryID: "/Users/me/app/", stderr: String(repeating: "e", count: 500), loginShell: fish)
    #expect(
      event.message
        == "Pull request refresh failed for /Users/me/app/: commandFailed: Command failed: gh api graphql; stderr: "
        + String(repeating: "e", count: 200))
    let direct = Self.refreshFailure(repositoryID: "/Users/me/app/", stderr: String(repeating: "e", count: 300))
    #expect(ActivityDigest.signature(of: event) == ActivityDigest.signature(of: direct))
  }

  @Test func spacedPathMaskStartsAtAWordAndStopsAtTheNextPath() {
    #expect(ActivityDigest.mask("fetch/prune failed for /p/: x") == "fetch<path> failed for <path>: x")
    #expect(ActivityDigest.mask("fetch/push timed out for /p/: x") == "fetch<path> timed out for <path>: x")
    #expect(ActivityDigest.mask("ran /bin/a prune for /my repo/: x") == "ran <path> prune for <path>: x")
    #expect(ActivityDigest.mask("ran /bin/a push for ~/my repo/: x") == "ran <path> push for <path>: x")
  }

  @Test func spacedPathEndingASentenceIsMaskedWhole() {
    #expect(ActivityDigest.mask("no layout for /Users/me/Client Work/app/.") == "no layout for <path>.")
    #expect(ActivityDigest.mask("no layout for /Users/me/app/.") == "no layout for <path>.")
    #expect(ActivityDigest.mask("skipped /a/. then /my repo/: x") == "skipped <path>. then <path>: x")
    #expect(ActivityDigest.mask("read /Users/me/.config twice") == "read <path> twice")
  }

  @Test func otherLongMessagesAreCutAfterTheirPathsAreMasked() {
    let tail = String(repeating: "the remote end hung up; ", count: 30)
    let short = ActivityEvent.log(
      .error, category: "Git", message: "Sync failed for /Users/me/app/: \(tail)", source: "mac")
    let long = ActivityEvent.log(
      .error, category: "Git", message: "Sync failed for /Users/me/Client Work/a-much-longer-name/: \(tail)",
      source: "mac")
    #expect(short.message == long.message)
    #expect(short.message?.hasPrefix("Sync failed for <path>: the remote end") == true)
    #expect(ActivityDigest.signature(of: short) == ActivityDigest.signature(of: long))
  }

  @Test func newProblemsComeFirstAndKnownOnesAreNotNew() {
    let old = ActivityEvent.log(.error, category: "Git", message: "fetch failed", source: "mac", timestamp: Self.at(30))
    let again = ActivityEvent.log(
      .error, category: "Git", message: "fetch failed", source: "mac", timestamp: Self.at(2))
    let fresh = ActivityEvent.log(
      .warning, category: "Remote", message: "push rejected", source: "mac", timestamp: Self.at(1))
    let digest = ActivityDigest(events: [old, again, fresh], reports: [], window: Self.window)

    #expect(digest.problems.map(\.signature) == ["[Remote] push rejected", "[Git] fetch failed"])
    #expect(digest.problems.map(\.isNew) == [true, false])
    #expect(digest.markdown(timeZone: .gmt).contains("- NEW warning ×1 [sig:"))
  }

  @Test func failedOutcomesAreProblems() {
    let failed = ActivityEvent(
      timestamp: Self.at(1), source: "iPhone-1", event: "quick_worktree", level: .info, outcome: .failed,
      message: "timed out")
    let digest = ActivityDigest(events: [failed], reports: [], window: Self.window)
    #expect(digest.problems.first?.signature == "quick_worktree timed out")
    #expect(digest.problems.first?.level == .warning)
  }

  @Test func reportsAStormOnceWithItsLength() {
    let events =
      (0..<5).map { Self.event("chat_send", Self.at(3, seconds: Double($0) * 5), source: "iPad-1") }
      + [Self.event("chat_send", Self.at(2), source: "iPad-1")]
    let digest = ActivityDigest(events: events, reports: [], window: Self.window)
    #expect(digest.storms.count == 1)
    #expect(digest.storms.first?.count == 5)
    #expect(digest.storms.first?.source == "iPad-1")
  }

  @Test func repeatsOnDifferentSurfacesAreNotAStorm() {
    let events = ["AAAAAAAA", "BBBBBBBB", "CCCCCCCC"].enumerated().map { index, surface in
      Self.event(
        "push_tapped", Self.at(3, seconds: Double(index) * 5), source: "iPhone-1",
        attributes: ["kind": "tab", "surface": surface])
    }
    #expect(ActivityDigest(events: events, reports: [], window: Self.window).storms.isEmpty)
  }

  @Test func repeatsOnOneSurfaceAreAStormNamingIt() {
    let events = (0..<3).map {
      Self.event(
        "push_tapped", Self.at(3, seconds: Double($0) * 5), source: "iPhone-1",
        attributes: ["kind": "tab", "surface": "AAAAAAAA"])
    }
    let digest = ActivityDigest(events: events, reports: [], window: Self.window)
    #expect(digest.storms.count == 1)
    #expect(digest.storms.first?.count == 3)
    #expect(digest.storms.first?.surface == "AAAAAAAA")
    #expect(digest.markdown().contains("(surface AAAAAAAA)"))
  }

  @Test func answersInARowOnOneSurfaceAreNotAStorm() {
    let events = (0..<5).map {
      Self.event(
        "choice_answered", Self.at(3, seconds: Double($0) * 5), source: "iPhone-1",
        attributes: ["kind": "choice", "surface": "AAAAAAAA"])
    }
    #expect(ActivityDigest(events: events, reports: [], window: Self.window).storms.isEmpty)
  }

  @Test func logLinesNeverCountAsAStorm() {
    let events = (0..<5).map {
      ActivityEvent.log(
        .info, category: "ssh", message: "dial", source: "mac", timestamp: Self.at(3, seconds: Double($0)))
    }
    #expect(ActivityDigest(events: events, reports: [], window: Self.window).storms.isEmpty)
  }

  @Test func flagsSlowAgainstAThresholdAndAgainstHistory() {
    let history = (0..<5).map { Self.event("connect", Self.at(48 + Double($0)), durationMs: 400) }
    let today = [600, 1_800, 2_000].enumerated().map {
      Self.event("connect", Self.at(Double($0.offset + 1)), durationMs: $0.element)
    }
    let fine = (0..<3).map { Self.event("quick_worktree", Self.at(Double($0 + 1)), durationMs: 900) }
    let digest = ActivityDigest(events: history + today + fine, reports: [], window: Self.window)
    #expect(digest.slow.map(\.event) == ["connect"])
    #expect(digest.slow.first?.baselineP95Ms == 400)
    #expect(digest.slow.first?.p95Ms == 2_000)
  }

  @Test func timesThatSpannedTheBackgroundStayOutOfSlow() {
    let today = [240, 250, 260].enumerated().map {
      Self.event("connect", Self.at(Double($0.offset + 1)), durationMs: $0.element)
    }
    let suspended = ActivityEvent(
      timestamp: Self.at(4), source: "mac", event: "connect", durationMs: 3_374_150,
      attributes: [ActivityDigest.spannedBackgroundAttribute: "true"])
    let digest = ActivityDigest(events: today + [suspended], reports: [], window: Self.window)
    #expect(digest.slow.isEmpty)
  }

  @Test func listsReportsInTheWindowAndQuietFeatures() {
    let reports = [
      ActivityDigest.Report(source: "iPhone-1", name: "unclean-exit-2026-12-16T080000Z-AB12.txt", modified: Self.at(4)),
      ActivityDigest.Report(source: "iPhone-1", name: "crash-2026-12-01T080000Z-AB12.json", modified: Self.at(300)),
    ]
    let events = [Self.event("worktree_pinned", Self.at(50)), Self.event("app_quit", Self.at(1))]
    let digest = ActivityDigest(events: events, reports: reports, window: Self.window)
    #expect(digest.reports.map(\.kind) == ["unclean-exit"])
    let unclean = ActivityEvent(
      timestamp: Self.at(4), source: "iPhone-1", event: "unclean_exit", level: .warning, outcome: .failed)
    #expect(ActivityDigest(events: [unclean], reports: [], window: Self.window).problems.isEmpty)
    #expect(digest.quiet == ["worktree_pinned"])
    #expect(!digest.isQuiet)
  }

  @Test func leavesSimulatorReportsOut() {
    let name = "unclean-exit-simulator-2026-12-16T080000Z-AB12.txt"
    let report = ActivityDigest.Report(source: "iPhone-SIM", name: name, modified: Self.at(4))
    #expect(report.kind == "unclean-exit")
    #expect(ActivityDigest.Report.date(fromName: name) != nil)
    let digest = ActivityDigest(events: [], reports: [report], window: Self.window)
    #expect(digest.reports.isEmpty)
    #expect(digest.isQuiet)
  }

  @Test func readsTheTimeInAReportName() {
    let date = ActivityDigest.Report.date(fromName: "unclean-exit-2026-12-05T012611Z-4AFE.txt")
    #expect(date == (try? Date("2026-12-05T01:26:11Z", strategy: .iso8601)))
    #expect(ActivityDigest.Report.date(fromName: "breadcrumbs.log") == nil)
  }

  @Test func aQuietDaySaysSo() {
    let digest = ActivityDigest(events: [Self.event("app_quit", Self.at(1))], reports: [], window: Self.window)
    #expect(digest.markdown(timeZone: .gmt).contains("- Nothing needs a look."))
  }
}

@MainActor
struct ActivityEventReducerTests {
  private nonisolated final class Captured: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [(String, [String: String])] = []
    var events: [(String, [String: String])] { lock.withLock { storage } }
    func append(_ name: String, _ properties: [String: Any]?) {
      let strings = (properties ?? [:]).mapValues { String(describing: $0) }
      lock.withLock { storage.append((name, strings)) }
    }
  }

  private func makeHookEvent(_ name: String, surfaceID: UUID) -> AgentHookEvent {
    let json = #"{"event": "\#(name)", "agent": "claude", "surface_id": "\#(surfaceID.uuidString)"}"#
    guard let event = try? JSONDecoder().decode(AgentHookEvent.self, from: Data(json.utf8)) else {
      preconditionFailure("Failed to parse test event")
    }
    return event
  }

  @Test func agentSessionStartAndEndAreRecordedOnce() {
    let captured = Captured()
    let surfaceID = UUID()
    var state = AgentPresenceFeature.State()
    let reducer = AgentPresenceFeature()
    withDependencies {
      $0.analyticsClient = AnalyticsClient(capture: { captured.append($0, $1) }, identify: { _ in })
    } operation: {
      _ = reducer.reduce(into: &state, action: .hookEventReceived(makeHookEvent("session_start", surfaceID: surfaceID)))
      _ = reducer.reduce(into: &state, action: .hookEventReceived(makeHookEvent("busy", surfaceID: surfaceID)))
      _ = reducer.reduce(into: &state, action: .surfaceClosed(surfaceID))
    }
    let surface = String(surfaceID.uuidString.prefix(8))
    #expect(captured.events.map(\.0) == ["agent_session_started", "agent_session_ended"])
    #expect(captured.events.first?.1 == ["agent": "claude", "surface": surface])
  }

  @Test func restoredSessionsAreNotNewSessions() {
    let surfaceID = UUID()
    let key = AgentPresenceFeature.PresenceKey(agent: .claude, surfaceID: surfaceID)
    let events = AgentPresenceFeature.sessionEvents(
      before: [:], after: [key: .init(pids: [])], action: .restoreFromSnapshotChecked(records: [:]))
    #expect(events.isEmpty)
  }

  @Test func failedDeleteIsRecorded() async {
    let captured = Captured()
    let worktreeID = Worktree.ID("/tmp/repo/wt")
    let store = TestStore(initialState: RepositoriesFeature.State()) {
      RepositoriesFeature()
    } withDependencies: {
      $0.analyticsClient.capture = { captured.append($0, $1) }
    }
    store.exhaustivity = .off
    await store.send(.deleteWorktreeFailed("permission denied", worktreeID: worktreeID))
    #expect(captured.events.map(\.0) == ["worktree_deleted"])
    #expect(captured.events.first?.1 == ["outcome": "failed", "message": "permission denied"])
  }
}
