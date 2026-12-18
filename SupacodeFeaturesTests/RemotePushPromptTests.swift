import Foundation
import SupacodeRemoteKit
import Testing

/// Fork (actionable pushes): the prompt a push carries, its identity, its
/// buttons and the keys they press. Synthetic prompt text only.
struct RemotePushPromptTests {
  static let surface = "7956E9AF-FFEA-4556-9598-B36295390209"

  static let question = ClaudeScreen(lines: [
    "Which fruit should the demo use?",
    "",
    "❯ 1. Apple",
    "  2. Banana",
    "  3. Cherry",
    "  4. Type something.",
    "",
    "Enter to select · ↑/↓ to navigate · Esc to cancel",
  ])

  static let plan = ClaudeScreen(lines: [
    "Would you like to proceed?",
    "",
    "❯ 1. Yes, and auto-accept edits",
    "  2. Yes, and manually approve edits",
    "  3. No, keep planning",
    "",
    "ctrl+g to edit in Nvim · ~/.claude/plans/demo.md",
  ])

  static let permission = ClaudeScreen(lines: [
    "Do you want to run this command?",
    "",
    "❯ 1. Yes",
    "  2. Yes, and don't ask again for echo commands",
    "  3. No, and tell Claude what to do differently (esc)",
    "",
    "Esc to cancel",
  ])

  static let multiSelect = ClaudeScreen(lines: [
    "Which toppings?",
    "",
    "❯ 1. [ ] Cheese",
    "  2. [✔] Olives",
    "",
    "Enter to select · Esc to cancel",
  ])

  static func prompt(_ screen: ClaudeScreen, plan: String? = nil) -> RemotePushPrompt? {
    RemotePushPrompt(surfaceID: surface, screen: screen, plan: plan)
  }

  // MARK: Payload.

  private struct LegacyPayload: Decodable, Equatable {
    var kind: String
    var worktreeID: String?
    var surfaceID: String?
  }

  @Test func payloadFromAnOlderMacDecodesWithoutAPrompt() throws {
    let json = #"{"kind":"awaitingInput","worktreeID":"%2Frepo","surfaceID":"S"}"#
    let payload = try JSONDecoder().decode(RemotePushPayload.self, from: Data(json.utf8))
    #expect(payload == RemotePushPayload(kind: .awaitingInput, worktreeID: "%2Frepo", surfaceID: "S"))
    #expect(payload.prompt == nil)
  }

  @Test func payloadWithAPromptRoundTripsAndAnOlderPhoneStillReadsIt() throws {
    let prompt = try #require(Self.prompt(Self.question))
    let payload = RemotePushPayload(
      kind: .awaitingInput, worktreeID: "%2Frepo", surfaceID: Self.surface, prompt: prompt)
    let data = try JSONEncoder().encode(payload)
    #expect(try JSONDecoder().decode(RemotePushPayload.self, from: data) == payload)
    let legacy = try JSONDecoder().decode(LegacyPayload.self, from: data)
    #expect(legacy == LegacyPayload(kind: "awaitingInput", worktreeID: "%2Frepo", surfaceID: Self.surface))
  }

  @Test func payloadWithoutAPromptEncodesNoPromptKey() throws {
    let data = try JSONEncoder().encode(RemotePushPayload(kind: .finished, worktreeID: nil, surfaceID: "S"))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["prompt"] == nil)
  }

  @Test func aPromptThisBuildCannotReadStillOpensItsTab() throws {
    let json = #"{"kind":"awaitingInput","surfaceID":"S","prompt":{"kind":"somethingNewer","promptID":"x"}}"#
    let payload = try JSONDecoder().decode(RemotePushPayload.self, from: Data(json.utf8))
    #expect(payload.surfaceID == "S")
    #expect(payload.prompt == nil)
  }

  // MARK: Identity.

  @Test func promptIDIsStableAcrossLaunchesAndPlatforms() {
    // Pinned: the Mac and the phone must agree, whatever build each runs.
    #expect(RemotePushPrompt.promptID(surfaceID: Self.surface, screen: Self.question) == "14f74d1ff5673c80")
    #expect(Self.prompt(Self.question)?.promptID == "14f74d1ff5673c80")
    #expect(
      RemotePushPrompt.promptID(surfaceID: Self.surface.lowercased(), screen: Self.question) == "14f74d1ff5673c80")
  }

  @Test func promptIDChangesWithTheSurfaceTheQuestionOrAChoice() {
    let base = RemotePushPrompt.promptID(surfaceID: "S", question: "Pick one", choices: ["1. Foo", "2. Bar"])
    #expect(RemotePushPrompt.promptID(surfaceID: "T", question: "Pick one", choices: ["1. Foo", "2. Bar"]) != base)
    #expect(RemotePushPrompt.promptID(surfaceID: "S", question: "Pick two", choices: ["1. Foo", "2. Bar"]) != base)
    #expect(RemotePushPrompt.promptID(surfaceID: "S", question: "Pick one", choices: ["1. Foo", "2. Baz"]) != base)
    #expect(RemotePushPrompt.promptID(surfaceID: "S", question: "Pick one", choices: ["1. Foo2. Bar"]) != base)
    #expect(RemotePushPrompt.promptID(surfaceID: "S", question: "Pick one", choices: ["1. Foo", "2. Bar"]) == base)
  }

  @Test func aScreenWithoutAPromptHasNoIdentity() {
    let idle = ClaudeScreen(lines: ["> ", "", "? for shortcuts"])
    #expect(RemotePushPrompt.promptID(surfaceID: Self.surface, screen: idle) == nil)
    #expect(Self.prompt(idle) == nil)
  }

  @Test func tickingAMultiSelectBoxKeepsThePromptsIdentity() {
    var ticked = Self.multiSelect
    ticked.choices[0].isChecked = true
    #expect(
      RemotePushPrompt.promptID(surfaceID: Self.surface, screen: ticked)
        == RemotePushPrompt.promptID(surfaceID: Self.surface, screen: Self.multiSelect))
  }

  // MARK: Content and categories.

  @Test func questionListsItsNumberedOptionsAndGetsOneButtonEach() throws {
    let prompt = try #require(Self.prompt(Self.question))
    #expect(prompt.kind == .question)
    #expect(prompt.question == "Which fruit should the demo use?")
    // The free-text field isn't an option: "Other…" covers it.
    #expect(prompt.choices.map(\.label) == ["Apple", "Banana", "Cherry"])
    #expect(prompt.alertBody == "Which fruit should the demo use?\n1) Apple · 2) Banana · 3) Cherry")
    #expect(RemotePushCategory.identifier(for: prompt) == "CHOICE_3")
  }

  @Test func planShowsItsOpeningTextAndOneButtonPerWayToApprove() throws {
    let prompt = try #require(Self.prompt(Self.plan, plan: "# Demo plan\n\n1. Add the widget\n2. Test it\n"))
    #expect(prompt.kind == .plan)
    #expect(prompt.planSummary == "Demo plan\n1. Add the widget\n2. Test it")
    #expect(prompt.choices.map(\.number) == [1, 2])
    #expect(prompt.alertBody.hasPrefix("Demo plan\n1. Add the widget"))
    #expect(prompt.alertBody.hasSuffix("1) Yes, and auto-accept edits · 2) Yes, and manually approve edits"))
    #expect(RemotePushCategory.identifier(for: prompt) == "PLAN_APPROVAL_2")
  }

  @Test func planWithOneWayToApproveUsesThePlainCategory() {
    let prompt = RemotePushPrompt(
      kind: .plan, promptID: "p", question: "Would you like to proceed?",
      choices: [.init(number: 1, label: "Yes")], planSummary: "Demo plan")
    #expect(RemotePushCategory.identifier(for: prompt) == "PLAN_APPROVAL")
    #expect(prompt.alertBody == "Demo plan")
  }

  @Test func permissionGetsAllowAndDeny() throws {
    let prompt = try #require(Self.prompt(Self.permission))
    #expect(prompt.kind == .permission)
    #expect(RemotePushCategory.identifier(for: prompt) == "PERMISSION")
  }

  @Test func multiSelectAndLongListsGetNoButtons() throws {
    let multi = try #require(Self.prompt(Self.multiSelect))
    #expect(multi.isMultiSelect)
    #expect(RemotePushCategory.identifier(for: multi) == nil)
    let five = RemotePushPrompt(
      kind: .question, promptID: "p", question: "Pick one",
      choices: (1...5).map { .init(number: $0, label: "Option \($0)") })
    #expect(RemotePushCategory.identifier(for: five) == nil)
    let one = RemotePushPrompt(
      kind: .question, promptID: "p", question: "Pick one", choices: [.init(number: 1, label: "Only")])
    #expect(RemotePushCategory.identifier(for: one) == nil)
    for count in 2...4 {
      let prompt = RemotePushPrompt(
        kind: .question, promptID: "p", question: "Pick one",
        choices: (1...count).map { .init(number: $0, label: "Option \($0)") })
      #expect(RemotePushCategory.identifier(for: prompt) == "CHOICE_\(count)")
    }
  }

  @Test func everyCategoryAPushCanAskForIsRegistered() {
    let registered = RemotePushCategory.all
    #expect(
      Set(registered.map(\.identifier)) == [
        "PLAN_APPROVAL", "PLAN_APPROVAL_2", "PLAN_APPROVAL_3", "PLAN_APPROVAL_4",
        "CHOICE_2", "CHOICE_3", "CHOICE_4", "PERMISSION",
      ])
    let choice3 = registered.first { $0.identifier == "CHOICE_3" }
    #expect(choice3?.actions.map(\.title) == ["1", "2", "3", "Other…"])
    #expect(choice3?.actions.last?.isTextInput == true)
    let plan = registered.first { $0.identifier == "PLAN_APPROVAL" }
    #expect(plan?.actions.map(\.title) == ["Approve", "Reject with feedback"])
    let permission = registered.first { $0.identifier == "PERMISSION" }
    #expect(permission?.actions.map(\.title) == ["Allow", "Deny"])
    // Every button maps back to an action.
    for action in registered.flatMap(\.actions) {
      #expect(RemotePromptAction(identifier: action.identifier, text: "words") != nil)
    }
  }

  @Test func longTextIsClippedSoThePushFitsAPNs() throws {
    let long = ClaudeScreen(
      prompt: String(repeating: "word ", count: 400),
      choices: (1...9).map { .init(number: $0, label: String(repeating: "é", count: 200)) })
    let prompt = try #require(Self.prompt(long))
    #expect(prompt.choices.count == 9)
    let payload = RemotePushPayload(
      kind: .awaitingInput, worktreeID: "%2Frepo", surfaceID: Self.surface, prompt: prompt)
    let alert = APNsRequestBuilder.Alert(title: "repo", body: prompt.alertBody, payload: payload, threadID: "%2Frepo")
    #expect(try APNsRequestBuilder.body(for: alert).count < 4096)
  }

  // MARK: APNs.

  @Test func apnsBodySetsTheCategoryOnlyWhenThePromptHasButtons() throws {
    func aps(_ prompt: RemotePushPrompt?) throws -> [String: Any] {
      let alert = APNsRequestBuilder.Alert(
        title: "repo", body: "body",
        payload: RemotePushPayload(kind: .awaitingInput, worktreeID: "%2Frepo", surfaceID: "S", prompt: prompt),
        threadID: "%2Frepo")
      let object = try #require(
        try JSONSerialization.jsonObject(with: APNsRequestBuilder.body(for: alert)) as? [String: Any])
      return try #require(object["aps"] as? [String: Any])
    }
    let question = try aps(Self.prompt(Self.question))
    #expect(question["category"] as? String == "CHOICE_3")
    #expect(question["interruption-level"] as? String == "time-sensitive")
    #expect(question["thread-id"] as? String == "%2Frepo")
    #expect(try aps(Self.prompt(Self.multiSelect))["category"] == nil)
    #expect(try aps(nil)["category"] == nil)
  }

  // MARK: Actions.

  @Test func buttonsPressTheKeysTheLiveScreenShows() {
    #expect(RemotePromptAction.choice(2).steps(on: Self.question, kind: .question) == [.key(.two)])
    #expect(RemotePromptAction.choice(4).steps(on: Self.question, kind: .question) == nil)
    #expect(
      RemotePromptAction.text("  Mango \n").steps(on: Self.question, kind: .question) == [.key(.four), .text("Mango")])
    #expect(RemotePromptAction.text("  ").steps(on: Self.question, kind: .question) == nil)
    #expect(RemotePromptAction.choice(1).steps(on: Self.plan, kind: .plan) == [.key(.one)])
    // "No, keep planning" is not a way to approve.
    #expect(RemotePromptAction.choice(3).steps(on: Self.plan, kind: .plan) == nil)
    #expect(
      RemotePromptAction.text("Smaller steps").steps(on: Self.plan, kind: .plan)
        == [.key(.three), .text("Smaller steps")])
    #expect(RemotePromptAction.allow.steps(on: Self.permission, kind: .permission) == [.key(.one)])
    #expect(RemotePromptAction.deny.steps(on: Self.permission, kind: .permission) == [.key(.esc)])
    // Allow and Deny only mean something on a permission prompt.
    #expect(RemotePromptAction.allow.steps(on: Self.question, kind: .question) == nil)
    #expect(RemotePromptAction.deny.steps(on: Self.question, kind: .permission) == nil)
    #expect(RemotePromptAction.choice(1).steps(on: Self.multiSelect, kind: .question) == nil)
  }

  @Test func actionIdentifiersParse() {
    #expect(RemotePromptAction(identifier: RemotePromptAction.choiceIdentifier(3), text: nil) == .choice(3))
    #expect(RemotePromptAction(identifier: RemotePromptAction.textIdentifier, text: "hi") == .text("hi"))
    #expect(RemotePromptAction(identifier: RemotePromptAction.allowIdentifier, text: nil) == .allow)
    #expect(RemotePromptAction(identifier: RemotePromptAction.denyIdentifier, text: nil) == .deny)
    #expect(RemotePromptAction(identifier: "com.apple.UNNotificationDefaultActionIdentifier", text: nil) == nil)
  }
}
