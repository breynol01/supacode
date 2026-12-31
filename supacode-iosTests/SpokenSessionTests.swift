import ConcurrencyExtras
import Dependencies
import Foundation
import Sharing
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (remote voice): what the Siri action does with a project and a prompt.
struct SpokenSessionTests {
  static func project(_ name: String) -> RemoteProject {
    RemoteProject(id: "%2F\(name)", name: name, path: "/\(name)")
  }

  static func snapshot(_ names: [String]) -> RemoteSnapshot {
    RemoteSnapshot(
      hostName: "Test Mac", generatedAt: Date(timeIntervalSince1970: 0),
      repositories: names.map {
        RemoteRepository(
          id: "%2F\($0)", name: $0, path: "/\($0)", remoteHost: nil, isGitRepository: true, worktrees: [])
      })
  }

  let draft = LockIsolated<VoiceDraft?>(nil)
  let cache = LockIsolated<[RemoteProject]>([])
  let events = LockIsolated<[ActivityEvent]>([])

  private func withSession<Value>(
    mac: [String]? = nil, run: @escaping @Sendable (String) throws -> String = { _ in "" },
    _ work: (SpokenSession) async throws -> Value
  ) async rethrows -> Value {
    try await withDependencies {
      $0.defaultFileStorage = .inMemory
      $0.defaultAppStorage = .inMemory
      // Siri runs with the app in the background: only the exempt calls may dial (#150).
      $0.remoteClient.run = { _, _ in throw RemoteConnectionError.dialsSuspended }
      $0.remoteClient.snapshot = { _ in throw RemoteConnectionError.dialsSuspended }
      $0.remoteClient.runInBackground = { command, _ in try run(command) }
      $0.remoteClient.snapshotInBackground = { _ in
        guard let mac else { throw RemoteConnectionError.authenticationRejected }
        return Self.snapshot(mac)
      }
      $0.voiceSessionClient.projects = { [cache] in cache.value }
      $0.voiceSessionClient.saveProjects = { [cache] in cache.setValue($0) }
      $0.voiceSessionClient.draft = { [draft] in draft.value }
      $0.voiceSessionClient.saveDraft = { [draft] in draft.setValue($0) }
      $0.activityRecorder = ActivityRecorder { [events] event in events.withValue { $0.append(event) } }
    } operation: {
      @Shared(.hostConfig) var host
      $host.withLock { $0 = SessionLauncherTests.host }
      return try await work(SpokenSession())
    }
  }

  private static func reply(_ command: String) -> String {
    if command.contains("'upload'") { return "/inbox/prompt.txt" }
    return command.contains("worktree-new") ? "/repo/feature" : ""
  }

  @Test func startsAndForgetsTheWords() async throws {
    let commands = LockIsolated<[String]>([])
    let run: @Sendable (String) -> String = { command in
      commands.withValue { $0.append(command) }
      return Self.reply(command)
    }
    try await withSession(run: run) { session in
      try await session.start(projectID: "%2Forchard", projectName: "orchard", prompt: " Fix the retry ")
    }
    #expect(commands.value.count == 3)
    #expect(draft.value == nil)
    #expect(events.value.map(\.event) == ["voice_session"])
    #expect(events.value.map(\.outcome) == [.ok])
  }

  @Test func aFailureKeepsTheWordsAndLogsNoneOfThem() async throws {
    let run: @Sendable (String) throws -> String = { [draft] _ in
      #expect(draft.value?.text == "Fix the retry", "the words must be saved before anything is sent")
      throw RemoteConnectionError.authenticationRejected
    }
    try await withSession(run: run) { session in
      await #expect(throws: SpokenSession.Problem.self) {
        try await session.start(projectID: "%2Forchard", projectName: "orchard", prompt: "Fix the retry")
      }
    }
    #expect(draft.value?.text == "Fix the retry")
    #expect(draft.value?.projectID == "%2Forchard")
    #expect(draft.value?.problem?.isEmpty == false)
    #expect(events.value.map(\.outcome) == [.failed])
    #expect(events.value.allSatisfy { $0.message?.contains("Fix the retry") != true })
  }

  @Test func saysSoWhenOnlyTheWorktreeWasMade() async throws {
    let run: @Sendable (String) throws -> String = { command in
      if command.contains("'send'") { throw RemoteConnectionError.authenticationRejected }
      return Self.reply(command)
    }
    try await withSession(run: run) { session in
      await #expect {
        try await session.start(projectID: "%2Forchard", projectName: "orchard", prompt: "Fix it")
      } throws: {
        guard case SpokenSession.Problem.worktreeOnly("orchard", _) = $0 else { return false }
        return true
      }
    }
  }

  @Test func anEmptyPromptStartsNothing() async throws {
    let run: @Sendable (String) -> String = { _ in
      Issue.record("Nothing may run")
      return ""
    }
    try await withSession(run: run) { session in
      await #expect(throws: SpokenSession.Problem.emptyPrompt) {
        try await session.start(projectID: "%2Forchard", projectName: "orchard", prompt: "  ")
      }
    }
  }

  // MARK: Names.

  @Test func aClearNameComesBackAlone() async throws {
    cache.setValue(["orchard", "orion"].map(Self.project))
    #expect(try await withSession { await $0.candidates(for: "orchard") }.map(\.name) == ["orchard"])
  }

  /// Siri's own choice between these varies, so the action asks (`ProjectQuery.doubts`).
  @Test func aWholeNameComesBackAloneEvenInsideALongerOne() async throws {
    cache.setValue(["orion-agent", "orion"].map(Self.project))
    #expect(try await withSession { await $0.candidates(for: "orion") }.map(\.name) == ["orion"])
    let orion = ProjectEntity(Self.project("orion"))
    let doubts = try await withSession { _ in await ProjectQuery().doubts(about: orion, said: nil) }
    #expect(doubts.map(\.name) == ["orion", "orion-agent"])
  }

  /// Siri goes ahead with a lone result, so an unsure one brings company.
  @Test func anUnsureNameNeverComesBackAlone() async throws {
    cache.setValue(["orchard", "orion", "lighthouse"].map(Self.project))
    let names = try await withSession { await $0.candidates(for: "orcherds") }.map(\.name)
    #expect(names.first == "orchard")
    #expect(names.count > 1)
  }

  @Test func anUnknownNameAsksTheMacAgain() async throws {
    cache.setValue([Self.project("orchard")])
    #expect(
      try await withSession(mac: ["orchard", "lighthouse"]) { await $0.candidates(for: "lighthouse") }.map(\.name) == [
        "lighthouse"
      ])
    #expect(cache.value.count == 2)
  }
}
