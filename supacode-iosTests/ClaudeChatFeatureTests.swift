import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (remote hardening): an open chat stops talking to the Mac while the
/// app is out of the foreground (#150).
@MainActor
struct ClaudeChatFeatureTests {
  nonisolated static let surfaceID = "00000000-0000-0000-0000-0000000000B1"

  nonisolated static var streamLine: String {
    let response = ClaudeSessionResponse(sessionID: "s1", status: "idle", offset: 7, lines: [], screen: [])
    return String(decoding: try! JSONEncoder().encode(response), as: UTF8.self)
  }

  @Test func aPausedChatRunsNothingAndResumingFollowsFromTheStoredOffset() async {
    let clock = TestClock()
    let streams = LockIsolated<[String]>([])
    let runs = LockIsolated<[String]>([])
    // Held so the stream stays open until the reducer cancels it.
    let continuations = LockIsolated<[AsyncThrowingStream<String, any Error>.Continuation]>([])
    let store = TestStore(initialState: ClaudeChatFeature.State(surfaceID: Self.surfaceID, tabTitle: "claude")) {
      ClaudeChatFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.remoteClient.stream = { command, _ in
        streams.withValue { $0.append(command) }
        return AsyncThrowingStream { continuation in
          continuation.yield(Self.streamLine)
          continuations.withValue { $0.append(continuation) }
        }
      }
      $0.remoteClient.run = { command, _ in
        runs.withValue { $0.append(command) }
        return Self.streamLine
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    let commands = store.state.host.commands

    await store.send(.task) { $0.isStreaming = true }
    await store.receive(\.response.success) { $0.offset = 7 }
    #expect(streams.value == [commands.claudeFollow(surfaceID: Self.surfaceID, since: nil)])

    await store.send(.pause) {
      $0.isPaused = true
      $0.isStreaming = false
    }
    await store.receive(\.sidePanel.pause) { $0.sidePanel.isPaused = true }
    // What the closed connection and the view would otherwise set off.
    await store.send(.streamEnded(resume: false))
    await store.send(.poll)
    await store.send(.task)
    await store.send(.sidePanel(.poll))
    await clock.advance(by: .seconds(120))
    #expect(streams.value.count == 1)
    #expect(runs.value.isEmpty)
    #expect(!store.state.isStreaming)

    await store.send(.resume) {
      $0.isPaused = false
      $0.isStreaming = true
    }
    await store.receive(\.sidePanel.resume) { $0.sidePanel.isPaused = false }
    await store.receive(\.response.success)
    #expect(streams.value.last == commands.claudeFollow(surfaceID: Self.surfaceID, since: 7))
    #expect(runs.value.isEmpty)

    await store.send(.pause)
  }
}
