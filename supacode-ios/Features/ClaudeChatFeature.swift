import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit

/// Native view of a Claude Code session running in a Mac tab.
///
/// Reads the session's transcript and screen through `supacode remote claude`
/// and types through `supacode remote input`, which never takes over the
/// session's size: the Mac pane keeps its layout while the phone drives it.
@Reducer
struct ClaudeChatFeature {
  @ObservableState
  struct State: Equatable, Identifiable {
    @Shared(.hostConfig) var host
    var surfaceID: String
    var tabTitle: String
    var transcript = ClaudeTranscript()
    var sessionID: String?
    var status: String?
    var offset: Int?
    var screen = ClaudeScreen()
    var hasLoaded = false
    var draft = ""
    /// Shown faded until the transcript echoes it.
    var pendingPrompt: String?
    var error: String?
    var isSwitchingMode = false
    /// The plan behind an on-screen plan-approval prompt, from the Mac.
    var plan: String?
    var isShowingPlan = false
    /// A free-text choice ("Tell Claude what to change") was picked: the next
    /// send is its answer.
    var freeTextChoice: Int?
    /// Fork (remote send): files sent from the Mac, by ID.
    var attachments: IdentifiedArrayOf<RemoteAttachment> = []
    /// Downloaded previews, by attachment ID.
    var previews: [RemoteAttachment.ID: URL] = [:]
    /// Attachments whose original is downloading for the viewer.
    var openingAttachments: Set<RemoteAttachment.ID> = []
    var failedPreviews: Set<RemoteAttachment.ID> = []
    var viewer: AttachmentViewer?
    /// Fork (shared Claude panel): this session's sidebar panel, the same
    /// feature and view the Mac inspector draws. Shown in `.inspector`.
    var sidePanel: SidePanelFeature.State
    var isShowingSidePanel = false
    /// Multi-select boxes ticked here but not yet seen ticked on the Mac. A
    /// screen read already in flight when the digit went out still shows the
    /// old state; holding the tap stops the box flickering back. Each entry
    /// gives up after a few reads in case the key never landed.
    var pendingToggles: [Int: PendingToggle] = [:]
    /// Submit was tapped; the card stays (disabled) until the review page arrives.
    var isSubmittingMultiSelect = false

    var id: String { surfaceID }
    var isBusy: Bool { screen.isBusy || status == "busy" }
    var mode: ClaudeMode? {
      screen.mode ?? transcript.permissionMode.flatMap(ClaudeMode.init(transcriptValue:))
    }
    var title: String { transcript.title ?? tabTitle }
    /// Loaded, but no Claude Code process runs in this tab (exited or closed).
    var isSessionMissing: Bool { hasLoaded && sessionID == nil }
    /// Claude is showing a question or permission prompt. Anything typed now
    /// lands in that prompt (a slash command becomes its free-text answer),
    /// so only the choice buttons and Stop work until it's answered.
    var isAsking: Bool { !screen.choices.isEmpty }
    var canSend: Bool {
      (!isAsking || freeTextChoice != nil) && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && pendingPrompt == nil
    }

    struct PendingToggle: Equatable {
      var isChecked: Bool
      var readsLeft = 3
    }

    init(surfaceID: String, tabTitle: String) {
      self.surfaceID = surfaceID
      self.tabTitle = tabTitle
      self.sidePanel = SidePanelFeature.State(source: .claude(surfaceID: surfaceID), title: tabTitle)
    }
  }

  /// A sent file open full screen.
  struct AttachmentViewer: Equatable, Identifiable {
    var attachment: RemoteAttachment
    var url: URL
    var id: RemoteAttachment.ID { attachment.id }
  }

  enum Action: BindableAction {
    case binding(BindingAction<State>)
    case task
    case poll
    case response(Result<ClaudeSessionResponse, any Error>)
    case sendTapped
    case inputFinished(prompt: String?, Result<String, any Error>)
    case keyTapped(RemoteCommandBuilder.Key)
    case choiceTapped(Int)
    case multiSelectSubmitTapped
    case modeSelected(ClaudeMode)
    case modeSwitchFinished(ClaudeMode, reached: Bool)
    case slashCommand(String)
    case openTerminalTapped
    case attachmentAppeared(RemoteAttachment.ID)
    case attachmentTapped(RemoteAttachment.ID)
    case attachmentLoaded(RemoteAttachment.ID, RemoteAttachment.Variant, Result<URL, any Error>)
    case sidePanel(SidePanelFeature.Action)
    case delegate(Delegate)

    enum Delegate: Equatable {
      case openTerminal(surfaceID: String, title: String)
    }
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.attachmentClient) var attachmentClient
  @Dependency(\.continuousClock) var clock

  static let pollInterval: Duration = .milliseconds(1500)

  private enum CancelID: Hashable {
    case polling
    case poll
    case mode
    case preview(RemoteAttachment.ID)
  }

  var body: some ReducerOf<Self> {
    BindingReducer()
    Scope(state: \.sidePanel, action: \.sidePanel) { SidePanelFeature() }
    Reduce { state, action in
      switch action {
      case .binding, .delegate, .sidePanel:
        return .none

      case .task:
        return .run { [clock] send in
          await send(.poll)
          for await _ in clock.timer(interval: Self.pollInterval) {
            await send(.poll)
          }
        }
        .cancellable(id: CancelID.polling, cancelInFlight: true)

      case .poll:
        let command = state.host.commands.claudeSession(surfaceID: state.surfaceID, since: state.offset)
        let host = state.host
        return .run { send in
          await send(.response(Result { try await Self.fetch(remoteClient, command, host) }))
        }
        .cancellable(id: CancelID.poll, cancelInFlight: true)

      case .response(.success(let response)):
        state.error = nil
        if let sessionID = response.sessionID, let current = state.sessionID, sessionID != current {
          // `/clear` or a restart: a new transcript. Start over from its tail.
          state.transcript = ClaudeTranscript()
          state.sessionID = sessionID
          state.offset = nil
          return .send(.poll)
        }
        state.hasLoaded = true
        guard response.sessionID != nil else {
          // Claude exited or the tab closed: drop live state that no longer applies.
          state.sessionID = nil
          state.status = nil
          state.screen = ClaudeScreen()
          state.pendingPrompt = nil
          return .none
        }
        state.sessionID = response.sessionID
        state.status = response.status
        if let lines = response.lines { state.transcript.append(lines) }
        if let attachments = response.attachments {
          state.transcript.merge(attachments)
          for attachment in attachments { state.attachments[id: attachment.id] = attachment }
        }
        if let offset = response.offset { state.offset = offset }
        if let screen = response.screen {
          let next = ClaudeScreen(lines: screen).withDetails(from: state.transcript.pendingQuestions)
          if state.isSubmittingMultiSelect, next.isMultiSelect, next.choices.map(\.label) == state.screen.choices.map(\.label) {
            // A read from before Submit landed; keep the disabled card.
          } else {
            state.isSubmittingMultiSelect = false
            state.screen = Self.applyingPendingToggles(to: next, state: &state)
          }
        }
        if state.screen.isPlanApproval {
          if let plan = response.plan { state.plan = plan }
        } else {
          state.plan = nil
          state.isShowingPlan = false
        }
        if state.screen.choices.isEmpty {
          state.freeTextChoice = nil
          state.isSubmittingMultiSelect = false
        }
        if let pending = state.pendingPrompt, state.transcript.lastUserText == pending {
          state.pendingPrompt = nil
        }
        return .none

      case .response(.failure(let error)):
        state.hasLoaded = true
        state.error = error.localizedDescription
        return .none

      case .sendTapped:
        let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, state.pendingPrompt == nil else { return .none }
        if state.isAsking {
          // Only a picked free-text choice takes typed input; it answers the
          // prompt rather than starting a turn, so no optimistic bubble.
          guard state.freeTextChoice != nil else { return .none }
          state.draft = ""
          state.freeTextChoice = nil
          state.isShowingPlan = false
          return input(state, state.host.commands.claudeInput(surfaceID: state.surfaceID, text: text), prompt: nil)
        }
        state.draft = ""
        state.pendingPrompt = text
        return input(state, state.host.commands.claudeInput(surfaceID: state.surfaceID, text: text), prompt: text)

      case .inputFinished(_, .success):
        return .send(.poll)

      case .inputFinished(let prompt, .failure(let error)):
        state.error = error.localizedDescription
        if let prompt, state.pendingPrompt == prompt {
          state.pendingPrompt = nil
          if state.draft.isEmpty { state.draft = prompt }
        }
        return .none

      case .keyTapped(let key):
        return input(state, state.host.commands.claudeKey(surfaceID: state.surfaceID, key: key), prompt: nil)

      case .choiceTapped(let number):
        guard let key = RemoteCommandBuilder.Key.digit(number) else { return .none }
        if state.screen.choices.first(where: { $0.number == number })?.isFreeText == true {
          // The prompt stays up with a text field; the composer feeds it.
          state.freeTextChoice = number
          state.isShowingPlan = false
          return .send(.keyTapped(key))
        }
        if let index = state.screen.choices.firstIndex(where: { $0.number == number }),
          let checked = state.screen.choices[index].isChecked
        {
          // A digit toggles a multi-select box; the card stays up until Submit.
          guard !state.isSubmittingMultiSelect else { return .none }
          state.screen.choices[index].isChecked = !checked
          state.pendingToggles[number] = State.PendingToggle(isChecked: !checked)
          return .send(.keyTapped(key))
        }
        // Optimistically clear the card; the next poll shows what's really there.
        state.screen.choices = []
        state.screen.prompt = nil
        state.isShowingPlan = false
        return .send(.keyTapped(key))

      case .multiSelectSubmitTapped:
        guard state.screen.isMultiSelect, !state.isSubmittingMultiSelect else { return .none }
        // → opens Claude's "Review your answers" page, which replaces this
        // card (Submit answers / Cancel) on a later poll. Until then the card
        // stays, disabled, rather than vanishing and popping back.
        state.isSubmittingMultiSelect = true
        state.pendingToggles = [:]
        return .send(.keyTapped(.right))

      case .modeSelected(let target):
        guard target != state.mode, !state.isAsking else { return .none }
        state.isSwitchingMode = true
        let host = state.host
        let read = host.commands.claudeSession(surfaceID: state.surfaceID, since: Int.max)
        let press = host.commands.claudeKey(surfaceID: state.surfaceID, key: .shiftTab)
        return .run { [clock] send in
          // Shift-Tab cycles modes, and which modes are in the cycle depends on
          // the session's settings: press until the footer shows the target.
          // An unreadable footer (Claude mid-redraw or printing a notice) is
          // re-read, never pressed blind.
          var presses = 0
          for _ in 0..<12 {
            let response = try? await Self.fetch(remoteClient, read, host)
            if response != nil, response?.sessionID == nil { break }
            let screen = ClaudeScreen(lines: response?.screen ?? [])
            if screen.mode == target {
              await send(.modeSwitchFinished(target, reached: true))
              return
            }
            if screen.mode != nil {
              guard presses <= ClaudeMode.allCases.count else { break }
              _ = try? await remoteClient.run(press, host)
              presses += 1
            }
            try await clock.sleep(for: .milliseconds(600))
          }
          await send(.modeSwitchFinished(target, reached: false))
        }
        .cancellable(id: CancelID.mode, cancelInFlight: true)

      case .modeSwitchFinished(let target, let reached):
        state.isSwitchingMode = false
        if !reached { state.error = "Couldn't switch to \(target.label). Try again, or use the terminal." }
        return .send(.poll)

      case .slashCommand(let command):
        guard !state.isAsking else { return .none }
        return input(state, state.host.commands.claudeInput(surfaceID: state.surfaceID, text: command), prompt: nil)

      case .openTerminalTapped:
        return .send(.delegate(.openTerminal(surfaceID: state.surfaceID, title: state.tabTitle)))

      case .attachmentAppeared(let id):
        guard let attachment = state.attachments[id: id], attachment.hasPreview, state.previews[id] == nil,
          !state.failedPreviews.contains(id)
        else { return .none }
        return load(attachment, .preview, state)
          .cancellable(id: CancelID.preview(id), cancelInFlight: false)

      case .attachmentTapped(let id):
        guard let attachment = state.attachments[id: id], !state.openingAttachments.contains(id) else {
          return .none
        }
        state.openingAttachments.insert(id)
        return load(attachment, .original, state)

      case .attachmentLoaded(let id, .preview, .success(let url)):
        state.previews[id] = url
        return .none

      case .attachmentLoaded(let id, .preview, .failure):
        // The card falls back to an icon; tapping still opens the original.
        state.failedPreviews.insert(id)
        return .none

      case .attachmentLoaded(let id, .original, let result):
        state.openingAttachments.remove(id)
        switch result {
        case .success(let url):
          if let attachment = state.attachments[id: id] { state.viewer = AttachmentViewer(attachment: attachment, url: url) }
        case .failure(let error):
          state.error = "Couldn't open the file: \(error.localizedDescription)"
        }
        return .none
      }
    }
  }

  private func load(
    _ attachment: RemoteAttachment, _ variant: RemoteAttachment.Variant, _ state: State
  ) -> Effect<Action> {
    let host = state.host
    let surfaceID = state.surfaceID
    return .run { send in
      let result = await Result { try await attachmentClient.load(attachment, variant, surfaceID, host) }
      await send(.attachmentLoaded(attachment.id, variant, result))
    }
  }

  /// Lays boxes ticked here over a screen read that hasn't caught up yet.
  static func applyingPendingToggles(to screen: ClaudeScreen, state: inout State) -> ClaudeScreen {
    guard screen.isMultiSelect, !state.pendingToggles.isEmpty else {
      state.pendingToggles = [:]
      return screen
    }
    var screen = screen
    for (number, var pending) in state.pendingToggles {
      guard let index = screen.choices.firstIndex(where: { $0.number == number }),
        let checked = screen.choices[index].isChecked
      else {
        state.pendingToggles[number] = nil
        continue
      }
      pending.readsLeft -= 1
      if checked == pending.isChecked || pending.readsLeft <= 0 {
        state.pendingToggles[number] = nil
      } else {
        screen.choices[index].isChecked = pending.isChecked
        state.pendingToggles[number] = pending
      }
    }
    return screen
  }

  private func input(_ state: State, _ command: String, prompt: String?) -> Effect<Action> {
    let host = state.host
    return .run { [clock] send in
      let result = await Result { try await remoteClient.run(command, host) }
      if case .failure = result {
        // A hibernated tab can refuse the first write while it wakes.
        try await clock.sleep(for: .seconds(1))
        await send(.inputFinished(prompt: prompt, await Result { try await remoteClient.run(command, host) }))
      } else {
        await send(.inputFinished(prompt: prompt, result))
      }
    }
  }

  static func fetch(_ client: RemoteClient, _ command: String, _ host: HostConfig) async throws -> ClaudeSessionResponse
  {
    let output = try await client.run(command, host)
    return try JSONDecoder().decode(ClaudeSessionResponse.self, from: Data(output.utf8))
  }
}
