import ComposableArchitecture
import Testing

@testable import supacode

/// A minimal hand-rolled reducer (no `@Reducer` macro) so the test exercises
/// `logActions()` over a real base reduction with both a state write and an
/// effect.
private struct LogActionsCounter: Reducer {
  struct State: Equatable {
    var count = 0
    var ranEffect = false
  }
  enum Action: Equatable {
    case bump
    case effectFired
  }

  func reduce(into state: inout State, action: Action) -> Effect<Action> {
    switch action {
    case .bump:
      state.count += 1
      return .run { await $0(.effectFired) }
    case .effectFired:
      state.ranEffect = true
      return .none
    }
  }
}

/// `.logActions()` is a transparent passthrough when SUPACODE_LOG_ACTIONS is
/// unset, which is the default in every build and in the test process. It must
/// not change what the base reducer does to state or effects.
@MainActor
struct LogActionsReducerTests {
  @Test func passthroughPreservesStateMutationAndEffects() async {
    let store = TestStore(initialState: LogActionsCounter.State()) {
      LogActionsCounter().logActions()
    }
    await store.send(.bump) { $0.count = 1 }
    await store.receive(.effectFired) { $0.ranEffect = true }
  }

  @Test func reportingOffNeverBuildsLabel() {
    var labelBuilds = 0
    let label = ActionReporting.label(for: LogActionsCounter.Action.bump, isReporting: false) { _ in
      labelBuilds += 1
      return "label"
    }
    #expect(label == nil)
    #expect(labelBuilds == 0)
  }

  @Test func reportingOnBuildsLabelOncePerAction() {
    var labelBuilds = 0
    let label = ActionReporting.label(for: LogActionsCounter.Action.bump, isReporting: true) { action in
      labelBuilds += 1
      return debugCaseOutput(action)
    }
    #expect(label == "LogActionsCounter.Action.bump")
    #expect(labelBuilds == 1)
  }

  @Test func reportingIsReadPerAction() {
    var isReporting = false
    #expect(ActionReporting.label(for: LogActionsCounter.Action.bump, isReporting: isReporting) == nil)
    isReporting = true
    #expect(ActionReporting.label(for: LogActionsCounter.Action.bump, isReporting: isReporting) != nil)
  }

  @Test func typeNameCacheMatchesUncachedOutput() {
    let types: [Any.Type] = [
      LogActionsCounter.Action.self,
      LogActionsCounter.State.self,
      Int?.self,
      [String].self,
      [String: Int?].self,
      [[LogActionsCounter.Action]?].self,
      Result<Int, Never>.self,
    ]
    for type in types {
      for qualified in [true, false] {
        for genericsAbbreviated in [true, false] {
          let expected = TypeNameCache.uncachedName(
            type, qualified: qualified, genericsAbbreviated: genericsAbbreviated)
          let first = TypeNameCache.name(type, qualified: qualified, genericsAbbreviated: genericsAbbreviated)
          let second = TypeNameCache.name(type, qualified: qualified, genericsAbbreviated: genericsAbbreviated)
          #expect(first == expected)
          #expect(second == expected)
        }
      }
    }
  }

  @Test func typeNameOutputIsUnchanged() {
    #expect(TypeNameCache.name(LogActionsCounter.Action.self) == "LogActionsCounter.Action")
    #expect(TypeNameCache.name(Int?.self) == "Int?")
    #expect(TypeNameCache.name([String].self) == "[String]")
    #expect(TypeNameCache.name([String: Int].self) == "[String: Int]")
    #expect(debugCaseOutput(LogActionsCounter.Action.bump) == "LogActionsCounter.Action.bump")
  }
}
