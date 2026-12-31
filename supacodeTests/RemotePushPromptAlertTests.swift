import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (actionable pushes): the Mac side of a prompt's push. Synthetic text only.
struct RemotePushPromptAlertTests {
  static let surface = UUID(uuidString: "7956E9AF-FFEA-4556-9598-B36295390209")!

  static let prompt = RemotePushPrompt(
    kind: .question, promptID: "p1", question: "Which fruit should the demo use?",
    choices: [.init(number: 1, label: "Apple"), .init(number: 2, label: "Banana")])

  static let update = RemotePushClient.SurfaceUpdate(
    surfaceID: surface, activity: .awaitingInput, agentName: "Claude Code", runsClaude: true,
    worktreeID: "%2Frepo", worktreeName: "feature", repositoryName: "repo")

  @Test func awaitingPushWithAPromptShowsItAndNamesTheAgentInTheTitle() {
    let alert = RemotePushClient.alert(for: .awaitingInput, update: Self.update, prompt: Self.prompt)
    #expect(alert.title == "repo › feature · Claude Code")
    #expect(alert.body == "Which fruit should the demo use?\n1) Apple · 2) Banana")
    #expect(alert.payload.prompt == Self.prompt)
    #expect(alert.payload.surfaceID == Self.surface.uuidString)
    #expect(alert.threadID == "%2Frepo")
  }

  @Test func awaitingPushWithoutAPromptIsThePlainAlert() {
    let alert = RemotePushClient.alert(for: .awaitingInput, update: Self.update)
    #expect(alert.title == "repo › feature")
    #expect(alert.body == "Claude Code is waiting for you.")
    #expect(alert.payload.prompt == nil)
  }

  @Test func onlyAnAwaitingPushCarriesAPrompt() {
    let alert = RemotePushClient.alert(for: .finished, update: Self.update, prompt: Self.prompt)
    #expect(alert.body == "Claude Code finished.")
    #expect(alert.payload.prompt == nil)
  }

  @Test func agentNotificationForAPendingPromptCarriesItToo() {
    let notification = RemotePushClient.TerminalNotification(
      surfaceID: Self.surface, title: "Claude Code", body: "Needs your input", worktreeID: "%2Frepo",
      worktreeName: "feature")
    let alert = RemotePushClient.alert(for: notification, prompt: Self.prompt)
    #expect(alert.title == "feature: Claude Code")
    #expect(alert.body == "Which fruit should the demo use?\n1) Apple · 2) Banana")
    #expect(alert.payload.prompt == Self.prompt)
    #expect(RemotePushClient.alert(for: notification).body == "Needs your input")
  }

  @Test func actionableSwitchDefaultsOnAndGatesThePromptRead() throws {
    var settings = try JSONDecoder().decode(RemoteSettings.self, from: Data(#"{"pushEnabled":true}"#.utf8))
    #expect(settings.actionablePush)
    // No device could receive it yet.
    #expect(!settings.wantsPromptContent)
    settings.register(
      RemoteDevice(token: "abcd", environment: .sandbox, name: "iPhone", registeredAt: Date(timeIntervalSince1970: 0)))
    #expect(settings.wantsPromptContent)
    settings.actionablePush = false
    #expect(!settings.wantsPromptContent)
    let stored = try JSONDecoder().decode(RemoteSettings.self, from: JSONEncoder().encode(settings))
    #expect(!stored.actionablePush)
  }
}
