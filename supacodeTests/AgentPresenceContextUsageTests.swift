import ComposableArchitecture
import Foundation
import SupacodeSettingsShared
import Testing

@testable import supacode

@MainActor
struct AgentPresenceContextUsageTests {
  typealias Feature = AgentPresenceFeature

  private func key(_ agent: SkillAgent, _ surfaceID: UUID) -> Feature.PresenceKey {
    Feature.PresenceKey(agent: agent, surfaceID: surfaceID)
  }

  private func usage(_ surfaceID: UUID, _ percent: Int?, agent: SkillAgent = .claude) -> AgentContextUsage {
    AgentContextUsage(agent: agent, surfaceID: surfaceID, usedPercent: percent)
  }

  private func makeStore(_ state: Feature.State = .init()) -> TestStoreOf<Feature> {
    TestStore(initialState: state) { Feature() }
  }

  @Test func storesTheFigureAndAnnouncesTheSurface() async {
    let surfaceID = UUID()
    let store = makeStore()

    await store.send(.contextUsageReceived(usage(surfaceID, 42))) {
      $0.contextUsed = [self.key(.claude, surfaceID): 42]
    }
    await store.receive(\.delegate, .contextUsageChanged([surfaceID]))
  }

  @Test func anUnchangedFigureIsANoOp() async {
    let surfaceID = UUID()
    var state = Feature.State()
    state.contextUsed = [key(.claude, surfaceID): 42]
    let store = makeStore(state)

    await store.send(.contextUsageReceived(usage(surfaceID, 42)))
  }

  @Test func aMissingFigureClearsTheDial() async {
    let surfaceID = UUID()
    var state = Feature.State()
    state.contextUsed = [key(.claude, surfaceID): 42]
    let store = makeStore(state)

    await store.send(.contextUsageReceived(usage(surfaceID, nil))) {
      $0.contextUsed = [:]
    }
    await store.receive(\.delegate, .contextUsageChanged([surfaceID]))
  }

  @Test func closingTheSurfaceDropsItsFigure() async {
    let surfaceID = UUID()
    let otherID = UUID()
    var state = Feature.State()
    state.contextUsed = [key(.claude, surfaceID): 42, key(.claude, otherID): 10]
    let store = makeStore(state)

    await store.send(.surfaceClosed(surfaceID)) {
      $0.contextUsed = [self.key(.claude, otherID): 10]
    }
    await store.receive(\.delegate, .surfacesChanged([surfaceID]))
  }

  @Test func endingTheSessionPrunesItsFigure() async {
    let surfaceID = UUID()
    let store = makeStore()
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(
      .programStatusReceived(surfaceID: surfaceID, report: ProgramStatusReport(state: .working, app: "claude-code")))
    await store.receive(\.delegate)
    await store.send(.contextUsageReceived(usage(surfaceID, 55)))
    await store.receive(\.delegate)
    #expect(store.state.contextUsed[key(.claude, surfaceID)] == 55)

    // A live record keeps the figure through presence changes.
    await store.send(
      .programStatusReceived(surfaceID: surfaceID, report: ProgramStatusReport(state: .idle, app: "claude-code")))
    await store.receive(\.delegate)
    #expect(store.state.contextUsed[key(.claude, surfaceID)] == 55)

    // The session ends: the record goes, and the figure with it.
    await store.send(
      .programStatusReceived(surfaceID: surfaceID, report: ProgramStatusReport(state: .clear, app: "claude-code")))
    await store.receive(\.delegate)
    await store.receive(\.delegate, .contextUsageChanged([surfaceID]))
    #expect(store.state.contextUsed.isEmpty)
  }

  @Test func theRowShowsItsDeepestSession() {
    let first = UUID()
    let second = UUID()
    let elsewhere = UUID()
    var state = Feature.State()
    state.contextUsed = [
      key(.claude, first): 30,
      key(.claude, second): 72,
      key(.claude, elsewhere): 99,
    ]

    #expect(state.contextUsedPercent(across: [first, second], badgesEnabled: true) == 72)
    #expect(state.contextUsedPercent(across: [UUID()], badgesEnabled: true) == nil)
    #expect(state.contextUsedPercent(across: [first, second], badgesEnabled: false) == nil)
  }
}
