import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit
import Testing

/// Fork (shared Claude panel): built into both the macOS and the iOS test
/// bundles, so the panel behaves the same on the Mac inspector and the phone.
@MainActor
struct SidePanelFeatureTests {
  struct Unreachable: Error {}

  nonisolated static let claudeTab = "7956E9AF-FFEA-4556-9598-B36295390209"

  nonisolated static func claudeResponse(screen: [String] = []) -> String {
    let response = ClaudeSessionResponse(sessionID: "s1", status: "idle", offset: 0, lines: [], screen: screen)
    return String(decoding: try! JSONEncoder().encode(response), as: UTF8.self)
  }

  @Test func viewSourcePollsDecodesAndKeepsTheLastPanelOnFailure() async {
    let fail = LockIsolated(false)
    let commands = LockIsolated<[String]>([])
    let panel = SidePanel(humans: [SidePanel.HumanTask(id: "h1", title: "Check", status: "pending")])
    let store = TestStore(initialState: SidePanelFeature.State(surfaceID: "S2", title: "side")) {
      SidePanelFeature()
    } withDependencies: {
      $0.sidePanelClient.run = { command in
        commands.withValue { $0.append(command) }
        if fail.value { throw Unreachable() }
        return String(decoding: try JSONEncoder().encode(panel), as: UTF8.self)
      }
    }
    await store.send(.poll)
    await store.receive(\.response.success) {
      $0.hasLoaded = true
      $0.panel = panel
    }
    #expect(commands.value == ["'supacode' 'remote' 'view' '--surface' 'S2'"])
    #expect(store.state.pendingHumanCount == 1)
    fail.setValue(true)
    await store.send(.poll)
    await store.receive(\.response.failure) {
      $0.error = Unreachable().localizedDescription
    }
  }

  @Test func claudeSourceReadsTheSessionPanelAndAnEmptyAnswerMeansNothingYet() async {
    let commands = LockIsolated<[String]>([])
    let store = TestStore(initialState: SidePanelFeature.State(source: .claude(surfaceID: Self.claudeTab))) {
      SidePanelFeature()
    } withDependencies: {
      $0.sidePanelClient.run = { command in
        commands.withValue { $0.append(command) }
        return ""
      }
    }
    await store.send(.poll)
    await store.receive(\.response.success) { $0.hasLoaded = true }
    #expect(store.state.panel == nil)
    #expect(commands.value == ["'supacode' 'remote' 'panel' '--surface' '\(Self.claudeTab)'"])
  }

  @Test func claudeSourceTicksTypeDoneStraightIntoItsOwnTab() async {
    let commands = LockIsolated<[String]>([])
    var state = SidePanelFeature.State(source: .claude(surfaceID: Self.claudeTab))
    state.panel = SidePanel(sessionId: "s1", humans: [SidePanel.HumanTask(id: "h1", title: "Check", status: "pending")])
    let store = TestStore(initialState: state) {
      SidePanelFeature()
    } withDependencies: {
      $0.sidePanelClient.run = { command in
        commands.withValue { $0.append(command) }
        return command.contains("'claude'") ? Self.claudeResponse() : ""
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.humanTapped("h1")) { $0.updatingHumans = ["h1"] }
    await store.receive(\.humanUpdated) {
      $0.updatingHumans = []
      $0.panel?.humans?[0].status = "done"
    }
    // No claude-surface lookup: the panel is the tab's own.
    #expect(
      Array(commands.value.prefix(2)) == [
        "'supacode' 'remote' 'claude' '--surface' '\(Self.claudeTab)' '--since' '\(Int.max)' '--timeout' '10'",
        "'supacode' 'remote' 'input' '--surface' '\(Self.claudeTab)' '--text' '/done h1' '--timeout' '10'",
      ])
  }

  @Test func viewSourceTicksFindTheClaudeTabFirstAndSwipeDrops() async {
    let commands = LockIsolated<[String]>([])
    // The panel is its own split pane (S2); its session runs in another tab.
    var state = SidePanelFeature.State(surfaceID: "S2", title: "side")
    state.panel = SidePanel(
      sessionId: "s1",
      humans: [
        SidePanel.HumanTask(id: "h1", title: "Check", status: "pending"),
        SidePanel.HumanTask(id: "h2", title: "Old", status: "pending"),
      ])
    let store = TestStore(initialState: state) {
      SidePanelFeature()
    } withDependencies: {
      $0.sidePanelClient.run = { command in
        commands.withValue { $0.append(command) }
        if command.contains("'claude-surface'") { return Self.claudeTab }
        return command.contains("'claude'") ? Self.claudeResponse() : ""
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.humanTapped("h1")) { $0.updatingHumans = ["h1"] }
    await store.receive(\.humanUpdated) {
      $0.updatingHumans = []
      $0.panel?.humans?[0].status = "done"
    }
    await store.send(.humanDropped("h2"))
    await store.receive(\.humanUpdated) { $0.panel?.humans?[1].status = "dropped" }
    #expect(store.state.panel?.openHumans.isEmpty == true)
    let typed = commands.value.filter { $0.contains("'input'") }
    #expect(
      typed == [
        "'supacode' 'remote' 'input' '--surface' '\(Self.claudeTab)' '--text' '/done h1' '--timeout' '10'",
        "'supacode' 'remote' 'input' '--surface' '\(Self.claudeTab)' '--text' '/done drop h2' '--timeout' '10'",
      ])
    #expect(
      Array(commands.value.prefix(2)) == [
        "'supacode' 'remote' 'claude-surface' '--session' 's1'",
        "'supacode' 'remote' 'claude' '--surface' '\(Self.claudeTab)' '--since' '\(Int.max)' '--timeout' '10'",
      ])
  }

  @Test func aTickNeverTypesIntoAnOpenPrompt() async {
    let commands = LockIsolated<[String]>([])
    var state = SidePanelFeature.State(source: .claude(surfaceID: Self.claudeTab))
    state.panel = SidePanel(humans: [SidePanel.HumanTask(id: "h1", title: "Check", status: "pending")])
    let store = TestStore(initialState: state) {
      SidePanelFeature()
    } withDependencies: {
      $0.sidePanelClient.run = { command in
        commands.withValue { $0.append(command) }
        return Self.claudeResponse(
          screen: ["Which color do you prefer?", "❯ 1. Red", "  2. Blue", "Enter to select · Esc to cancel"])
      }
    }

    await store.send(.humanTapped("h1")) { $0.updatingHumans = ["h1"] }
    await store.receive(\.humanUpdated) {
      $0.updatingHumans = []
      $0.humanError = SidePanelFeature.HumanError.claudeIsAsking.localizedDescription
    }
    // A poll landing afterwards keeps the reason on screen.
    await store.send(.response(.success(store.state.panel))) { $0.hasLoaded = true }
    #expect(store.state.humanError == SidePanelFeature.HumanError.claudeIsAsking.localizedDescription)
    #expect(commands.value.allSatisfy { !$0.contains("'input'") })
    #expect(store.state.panel?.openHumans.count == 1)
    // An ID that isn't one word is never typed.
    await store.send(.humanTapped("h1 drop h2"))
    #expect(SidePanel.HumanTask.isTickable("h12"))
    #expect(!SidePanel.HumanTask.isTickable("h1; rm"))
  }

  // MARK: Pause and resume (#150).

  @Test func aPausedPanelRunsNothingUntilItIsResumed() async {
    let clock = TestClock()
    let commands = LockIsolated(0)
    let store = TestStore(initialState: SidePanelFeature.State(source: .claude(surfaceID: Self.claudeTab))) {
      SidePanelFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.sidePanelClient.run = { _ in
        commands.withValue { $0 += 1 }
        return ""
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    let polling = await store.send(.task)
    await store.receive(\.response.success)
    #expect(commands.value == 1)

    await store.send(.pause) { $0.isPaused = true }
    await clock.advance(by: .seconds(60))
    await store.send(.poll)
    await store.send(.task)
    #expect(commands.value == 1)

    await store.send(.resume) { $0.isPaused = false }
    await clock.advance(by: SidePanelFeature.pollInterval)
    await store.receive(\.response.success)
    #expect(commands.value == 2)
    await polling.cancel()
  }
}
