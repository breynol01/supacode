import ComposableArchitecture
import Darwin
import Foundation
import SupacodeSettingsShared
import Testing

@testable import supacode

@MainActor
struct BackgroundWorkTests {
  typealias Feature = AgentPresenceFeature

  // MARK: - Wrapper parsing.

  @Test func extractsTheEvalBodyFromAClaudeCodeWrapper() {
    let wrapper =
      "/bin/zsh -c source /Users/me/.claude/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null || true"
      + " && eval 'railway ssh -- python -m src.main --issue 2790' < /dev/null && pwd -P >| /tmp/cwd"
    #expect(
      BackgroundWorkProbe.displayCommand(fromWrapper: wrapper) == "railway ssh -- python -m src.main --issue 2790")
  }

  @Test(arguments: [
    #"zsh -c x && eval 'echo '"'"'hi'"'"' && sleep 5' < /dev/null && pwd -P"#,
    #"zsh -c x && eval 'echo '\''hi'\'' && sleep 5' < /dev/null && pwd -P"#,
  ])
  func undoesSingleQuoteEscapes(_ wrapper: String) {
    #expect(BackgroundWorkProbe.displayCommand(fromWrapper: wrapper) == "echo 'hi' && sleep 5")
  }

  @Test func unfamiliarShapeFallsBackToTheRawArgv() {
    let raw = "/bin/zsh -c source /Users/me/.claude/shell-snapshots/x.sh && make test"
    #expect(BackgroundWorkProbe.displayCommand(fromWrapper: raw) == raw)
  }

  // MARK: - Reducer.

  @Test func resultFillsTheRowSnapshotOnlyWhileIdle() {
    var state = Feature.State()
    let reducer = Feature()
    let surfaceID = UUID()
    _ = reducer.reduce(
      into: &state,
      action: .programStatusReceived(
        surfaceID: surfaceID, report: ProgramStatusReport(state: .idle, app: "claude-code")))
    _ = reducer.reduce(into: &state, action: .backgroundWorkResult([surfaceID: ["sleep 300"]]))

    #expect(state.rowSnapshot(across: [surfaceID], badgesEnabled: true).backgroundCommands == ["sleep 300"])

    _ = reducer.reduce(
      into: &state,
      action: .programStatusReceived(
        surfaceID: surfaceID, report: ProgramStatusReport(state: .working, app: "claude-code")))
    #expect(state.rowSnapshot(across: [surfaceID], badgesEnabled: true).backgroundCommands.isEmpty)
  }

  @Test func busySurfacesAreWorkingOrBlockedOnly() {
    var state = Feature.State()
    let reducer = Feature()
    let idle = UUID()
    let busy = UUID()
    let blocked = UUID()
    for (surface, status) in [(idle, ProgramStatusReport.State.idle), (busy, .working), (blocked, .blocked)] {
      _ = reducer.reduce(
        into: &state,
        action: .programStatusReceived(
          surfaceID: surface, report: ProgramStatusReport(state: status, app: "claude-code")))
    }
    #expect(Feature.busySurfaces(in: state) == [busy, blocked])
  }

  @Test func backgroundWorkAloneKeepsARowActive() {
    var row = SidebarItemFeature.State(
      id: WorktreeID("/tmp/wt"),
      repositoryID: "/tmp/repo",
      kind: .gitWorktree,
      name: "wt",
      branchName: "wt",
      subtitle: nil,
      workingDirectory: URL(fileURLWithPath: "/tmp/wt"),
      repositoryAccent: nil,
      isMainWorktree: false,
      isPinned: false,
      hasMergedBadge: false
    )
    #expect(SidebarActiveClassification.classify(row) == nil)
    row.agentSnapshot = Feature.RowSnapshot(backgroundCommands: ["sleep 600"])
    #expect(SidebarActiveClassification.classify(row) == .agent)
  }

  @Test func emptyResultClearsAndClosingASurfaceDropsIt() {
    var state = Feature.State()
    let reducer = Feature()
    let first = UUID()
    let second = UUID()
    _ = reducer.reduce(into: &state, action: .backgroundWorkResult([first: ["a"], second: ["b"]]))
    _ = reducer.reduce(into: &state, action: .surfaceClosed(first))
    #expect(state.backgroundWork == [second: ["b"]])
    _ = reducer.reduce(into: &state, action: .backgroundWorkResult([:]))
    #expect(state.backgroundWork.isEmpty)
  }

  // MARK: - Seeding presence from a live process (#107).

  private func claudeKey(_ surfaceID: UUID) -> Feature.PresenceKey {
    Feature.PresenceKey(agent: .claude, surfaceID: surfaceID)
  }

  @Test func liveClaudeOnARecordlessSurfaceSeedsAnIdleRecord() {
    var state = Feature.State()
    let surfaceID = UUID()
    let pid = getpid()

    _ = Feature().reduce(into: &state, action: .agentProcessesFound([surfaceID: [pid]]))

    #expect(state.records[claudeKey(surfaceID)] == Feature.PresenceRecord(activity: .idle, pids: [pid]))
    #expect(state.agents(forSurface: surfaceID, badgesEnabled: true) == [.claude])
    // What `WorktreeDetailView.claudePanelSurface` reads to pick the Claude tab.
    #expect(state.agentsBySurface()[surfaceID]?.map(\.agent) == [SkillAgent.claude.rawValue])
  }

  @Test func seedingLeavesAnExistingRecordAlone() {
    var state = Feature.State()
    let reducer = Feature()
    let surfaceID = UUID()
    _ = reducer.reduce(
      into: &state,
      action: .programStatusReceived(
        surfaceID: surfaceID, report: ProgramStatusReport(state: .working, app: "claude-code")))
    let before = state

    _ = reducer.reduce(into: &state, action: .agentProcessesFound([surfaceID: [getpid()]]))

    #expect(state == before)
  }

  @Test func laterReportUpdatesTheSeededRecordAndClearOnlyIdlesIt() {
    var state = Feature.State()
    let reducer = Feature()
    let surfaceID = UUID()
    let pid = getpid()
    _ = reducer.reduce(into: &state, action: .agentProcessesFound([surfaceID: [pid]]))

    _ = reducer.reduce(
      into: &state,
      action: .programStatusReceived(
        surfaceID: surfaceID, report: ProgramStatusReport(state: .working, app: "claude-code")))
    let working = Feature.PresenceRecord(activity: .busy, pids: [pid], source: .programStatus(.working))
    #expect(state.records == [claudeKey(surfaceID): working])

    _ = reducer.reduce(
      into: &state,
      action: .programStatusReceived(surfaceID: surfaceID, report: ProgramStatusReport(state: .clear)))
    #expect(state.records == [claudeKey(surfaceID): Feature.PresenceRecord(activity: .idle, pids: [pid])])
  }

  @Test func seededRecordGoesWhenItsPidDies() {
    var state = Feature.State()
    let reducer = Feature()
    let surfaceID = UUID()
    var deadPid: pid_t = 99_999
    while kill(deadPid, 0) == 0 || errno == EPERM { deadPid -= 1 }
    _ = reducer.reduce(into: &state, action: .agentProcessesFound([surfaceID: [deadPid]]))

    let snapshot = state.records.mapValues(\.pids)
    _ = reducer.reduce(
      into: &state,
      action: .livenessSweepResult(snapshot: snapshot, alive: Feature.liveness(forSnapshot: snapshot)))

    #expect(state.records.isEmpty)
    #expect(state.bySurface[surfaceID] == nil)
  }

  @Test func sweepReportsOnlySurfacesWithoutAClaudeRecord() async {
    let recorded = UUID()
    let unrecorded = UUID()
    let pid = getpid()
    var initial = Feature.State()
    initial.records[claudeKey(recorded)] = Feature.PresenceRecord(pids: [], source: .programStatus(.idle))
    initial.bySurface[recorded] = [.claude]
    let store = TestStore(initialState: initial) {
      Feature()
    } withDependencies: {
      $0.backgroundWorkClient = BackgroundWorkClient(
        commands: { _, _ in [:] },
        agentProcesses: { [recorded: [pid], unrecorded: [pid]] }
      )
    }

    await store.send(.livenessSweepTick)
    await store.receive(\.agentProcessesFound) {
      $0.records[self.claudeKey(unrecorded)] = Feature.PresenceRecord(pids: [pid])
      $0.bySurface[unrecorded] = [.claude]
    }
    await store.receive(\.delegate, .surfacesChanged([unrecorded]))
  }
}
