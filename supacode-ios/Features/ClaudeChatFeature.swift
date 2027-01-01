import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit

/// Native view of a Claude Code session running in a Mac tab.
///
/// Reads the session's transcript and screen through `supacode remote claude`:
/// one long-lived `--follow` stream that pushes changes as they happen, with
/// polling as the fallback (an older Mac, a stream that drops). Types through
/// `supacode remote input`, which never takes over the session's size: the
/// Mac pane keeps its layout while the phone drives it.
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
    /// The `--follow` stream feeds this chat, so nothing polls.
    var isStreaming = false
    /// The app left the foreground and closed the connection: nothing streams
    /// or polls until `resume` (#150).
    var isPaused = false
    var draft = ""
    /// Shown faded until the transcript echoes it.
    var pendingPrompt: String? {
      didSet {
        if pendingPrompt == nil {
          pendingPromptBaseline = nil
        } else if oldValue == nil {
          pendingPromptBaseline = transcript.promptCount
        }
      }
    }
    /// `transcript.promptCount` when `pendingPrompt` went out. Claude Code can
    /// record a prompt differently from what was typed (an attached image
    /// becomes "[Image #1] …"), so a newer prompt retires the bubble too.
    var pendingPromptBaseline: Int?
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
    /// Fork (quick worktree): Claude was just started from the phone, so the
    /// chat opens with the keyboard up.
    var focusComposerOnAppear = false
    /// Submit was tapped; the card stays (disabled) until the review page arrives.
    var isSubmittingMultiSelect = false
    /// Fork (remote upload): files attached to the draft, as chips above the composer.
    var outgoing: IdentifiedArrayOf<OutgoingChip> = []
    /// Picked items still being copied or scaled down.
    var preparingCount = 0
    /// Send was tapped and the chips are on their way to the Mac.
    var isUploading = false
    /// Why an attachment couldn't be added or sent. Apart from `error`, which
    /// the next good poll clears before it can be read.
    var attachmentError: String?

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
      guard pendingPrompt == nil, !isUploading, preparingCount == 0 else { return false }
      let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      // A question's free-text answer is typed into the prompt; files can't go there.
      if isAsking { return freeTextChoice != nil && hasText }
      return hasText || !outgoing.isEmpty
    }

    struct PendingToggle: Equatable {
      var isChecked: Bool
      var readsLeft = 3
    }

    init(surfaceID: String, tabTitle: String, focusComposerOnAppear: Bool = false) {
      self.surfaceID = surfaceID
      self.tabTitle = tabTitle
      self.focusComposerOnAppear = focusComposerOnAppear
      self.sidePanel = SidePanelFeature.State(source: .claude(surfaceID: surfaceID), title: tabTitle)
    }
  }

  /// A file attached to the draft.
  struct OutgoingChip: Equatable, Identifiable {
    var attachment: OutgoingAttachment
    /// Fraction sent, while it uploads.
    var progress: Double?
    /// Where it landed on the Mac. Kept across a failed send, so a retry
    /// uploads only what's missing.
    var remotePath: String?
    var id: OutgoingAttachment.ID { attachment.id }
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
    /// The stream stopped. `resume`: it ended cleanly after delivering (the
    /// Mac recycles followers), so start another instead of polling.
    case streamEnded(resume: Bool)
    case pause
    /// Back in the foreground: follows again from the current offset.
    case resume
    case response(Result<ClaudeSessionResponse, any Error>)
    case sendTapped
    case inputFinished(prompt: String?, Result<String, any Error>)
    case keyTapped(RemoteCommandBuilder.Key)
    case keysTapped([RemoteCommandBuilder.Key])
    case choiceTapped(Int)
    case multiSelectSubmitTapped
    case modeSelected(ClaudeMode)
    case modeSwitchFinished(ClaudeMode, reached: Bool)
    case slashCommand(String)
    case openTerminalTapped
    case attachmentAppeared(RemoteAttachment.ID)
    case attachmentTapped(RemoteAttachment.ID)
    case attachmentLoaded(RemoteAttachment.ID, RemoteAttachment.Variant, Result<URL, any Error>)
    case attachmentsPicked([AttachmentSource])
    case attachmentPickFailed(String)
    /// Text and files the Share Extension saved for this tab.
    case sharedItemsReceived(text: String?, sources: [AttachmentSource])
    case attachmentPrepared(Result<OutgoingAttachment, any Error>)
    case chipRemoveTapped(OutgoingAttachment.ID)
    case uploadProgress(OutgoingAttachment.ID, Double)
    case uploadFinished(OutgoingAttachment.ID, path: String)
    case uploadFailed(OutgoingAttachment.ID, String)
    case uploadsCompleted
    case sidePanel(SidePanelFeature.Action)
    case delegate(Delegate)

    enum Delegate: Equatable {
      case openTerminal(surfaceID: String, title: String)
    }
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.attachmentClient) var attachmentClient
  @Dependency(\.continuousClock) var clock
  @Dependency(\.activityRecorder) var activityRecorder  // Fork (activity log)

  static let pollInterval: Duration = .milliseconds(1500)
  /// Polls between attempts to stream again after the stream failed.
  static let pollsBeforeStreamRetry = 20
  /// The Mac sends a heartbeat every 10 s; this long without a line means the
  /// stream is dead.
  static let streamTimeout: Duration = .seconds(30)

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
        guard !state.isPaused else { return .none }
        return follow(&state)

      case .pause:
        guard !state.isPaused else { return .none }
        state.isPaused = true
        state.isStreaming = false
        state.isSwitchingMode = false
        return .merge(
          .cancel(id: CancelID.polling),
          .cancel(id: CancelID.poll),
          .cancel(id: CancelID.mode),
          .send(.sidePanel(.pause))
        )

      case .resume:
        guard state.isPaused else { return .none }
        state.isPaused = false
        return .merge(follow(&state), .send(.sidePanel(.resume)))

      case .streamEnded(let resume):
        // The disconnect ended it; falling back to polling would redial.
        guard !state.isPaused else { return .none }
        state.isStreaming = false
        if resume { return follow(&state) }
        return .run { [clock] send in
          await send(.poll)
          var polls = 1
          for await _ in clock.timer(interval: Self.pollInterval) {
            guard polls < Self.pollsBeforeStreamRetry else { break }
            await send(.poll)
            polls += 1
          }
          await send(.task)
        }
        .cancellable(id: CancelID.polling, cancelInFlight: true)

      case .poll:
        // The stream already carries every change, and a poll's lines would
        // land twice.
        guard !state.isStreaming, !state.isPaused else { return .none }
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
          return state.isStreaming ? follow(&state) : .send(.poll)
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
        if let pending = state.pendingPrompt,
          state.transcript.lastUserText == pending
            || state.transcript.promptCount > (state.pendingPromptBaseline ?? .max)
        {
          state.pendingPrompt = nil
        }
        return .none

      case .response(.failure(let error)):
        state.hasLoaded = true
        state.error = error.localizedDescription
        return .none

      case .sendTapped:
        let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state.pendingPrompt == nil, !state.isUploading, state.preparingCount == 0 else { return .none }
        if state.isAsking {
          // Only a picked free-text choice takes typed input; it answers the
          // prompt rather than starting a turn, so no optimistic bubble.
          guard state.freeTextChoice != nil, !text.isEmpty else { return .none }
          activityRecorder(
            "choice_answered", attributes: ["kind": "free_text", "surface": ActivityEvent.shortID(state.surfaceID)])
          state.draft = ""
          state.freeTextChoice = nil
          state.isShowingPlan = false
          return input(state, state.host.commands.claudeInput(surfaceID: state.surfaceID, text: text), prompt: nil)
        }
        if !state.outgoing.isEmpty {
          // Files first; the prompt goes out once every path is known.
          state.isUploading = true
          state.attachmentError = nil
          return upload(state)
        }
        guard !text.isEmpty else { return .none }
        activityRecorder("chat_send", attributes: ["attachments": "0"])
        state.draft = ""
        state.pendingPrompt = text
        return input(state, state.host.commands.claudeInput(surfaceID: state.surfaceID, text: text), prompt: text)

      case .attachmentsPicked(let sources):
        guard !sources.isEmpty else { return .none }
        state.preparingCount += sources.count
        state.attachmentError = nil
        return .run { send in
          for source in sources {
            await send(.attachmentPrepared(Result { try await attachmentClient.prepare(source) }))
          }
        }

      case .sharedItemsReceived(let text, let sources):
        if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
          state.draft = state.draft.isEmpty ? text : "\(state.draft)\n\(text)"
        }
        return .send(.attachmentsPicked(sources))

      case .attachmentPickFailed(let message):
        state.attachmentError = message
        return .none

      case .attachmentPrepared(let result):
        state.preparingCount = max(0, state.preparingCount - 1)
        switch result {
        case .success(let attachment):
          state.outgoing.append(OutgoingChip(attachment: attachment))
        case .failure(let error):
          state.attachmentError = error.localizedDescription
        }
        return .none

      case .chipRemoveTapped(let id):
        guard !state.isUploading else { return .none }
        state.outgoing.remove(id: id)
        state.attachmentError = nil
        return .none

      case .uploadProgress(let id, let fraction):
        state.outgoing[id: id]?.progress = fraction
        return .none

      case .uploadFinished(let id, let path):
        state.outgoing[id: id]?.progress = nil
        state.outgoing[id: id]?.remotePath = path
        return .none

      case .uploadFailed(let id, let message):
        activityRecorder("upload", outcome: .failed, message: message)
        // The draft and its chips stay, ready for another try.
        state.isUploading = false
        state.outgoing[id: id]?.progress = nil
        let name = state.outgoing[id: id]?.attachment.name ?? "the file"
        state.attachmentError = "Couldn't send \(name): \(message)"
        return .none

      case .uploadsCompleted:
        state.isUploading = false
        let paths = state.outgoing.compactMap(\.remotePath)
        guard paths.count == state.outgoing.count else { return .none }
        activityRecorder("upload", outcome: .ok, attributes: ["files": "\(paths.count)"])
        activityRecorder("chat_send", attributes: ["attachments": "\(paths.count)"])
        let prompt = RemoteUpload.prompt(text: state.draft, paths: paths)
        state.draft = ""
        state.outgoing = []
        state.pendingPrompt = prompt
        return input(state, state.host.commands.claudeInput(surfaceID: state.surfaceID, text: prompt), prompt: prompt)

      case .inputFinished(_, .success):
        return .send(.poll)

      case .inputFinished(let prompt, .failure(let error)):
        activityRecorder("chat_input", outcome: .failed, message: error.localizedDescription)
        state.error = error.localizedDescription
        if let prompt, state.pendingPrompt == prompt {
          state.pendingPrompt = nil
          if state.draft.isEmpty { state.draft = prompt }
        }
        return .none

      case .keyTapped(let key):
        return input(state, state.host.commands.claudeKey(surfaceID: state.surfaceID, key: key), prompt: nil)

      case .keysTapped(let keys):
        return input(state, state.host.commands.claudeKeys(surfaceID: state.surfaceID, keys: keys), prompt: nil)

      case .choiceTapped(let number):
        guard let key = RemoteCommandBuilder.Key.digit(number) else { return .none }
        let isTyping = state.screen.isTypingFreeText
        if state.screen.choices.first(where: { $0.number == number })?.isFreeText == true {
          // The prompt stays up with a text field; the composer feeds it.
          state.freeTextChoice = number
          state.isShowingPlan = false
          // Already in the field, a digit would be typed into the answer.
          return isTyping ? .none : .send(.keyTapped(key))
        }
        if isTyping {
          // In the "Type something" field digits are typed as text: ↑ leaves
          // the field, then the digit picks the choice.
          state.freeTextChoice = nil
          state.screen.isTypingFreeText = false
          return .send(.keysTapped([.up, key]))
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
        activityRecorder(
          "choice_answered", attributes: ["kind": "choice", "surface": ActivityEvent.shortID(state.surfaceID)])
        // Optimistically clear the card; the next poll shows what's really there.
        state.screen.choices = []
        state.screen.prompt = nil
        state.isShowingPlan = false
        return .send(.keyTapped(key))

      case .multiSelectSubmitTapped:
        guard state.screen.isMultiSelect, !state.isSubmittingMultiSelect else { return .none }
        activityRecorder(
          "choice_answered", attributes: ["kind": "multi_select", "surface": ActivityEvent.shortID(state.surfaceID)])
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
        activityRecorder("mode_switch", outcome: reached ? .ok : .failed, attributes: ["mode": "\(target)"])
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
          activityRecorder("attachment_open", outcome: .failed, message: error.localizedDescription)
          state.error = "Couldn't open the file: \(error.localizedDescription)"
        }
        return .none
      }
    }
  }

  /// Starts (or restarts) the stream from the current offset.
  private func follow(_ state: inout State) -> Effect<Action> {
    state.isStreaming = true
    let command = state.host.commands.claudeFollow(surfaceID: state.surfaceID, since: state.offset)
    let host = state.host
    return .merge(
      .cancel(id: CancelID.poll),
      .run { [clock, remoteClient] send in
        let lineCount = LockIsolated(0)
        let delivered = LockIsolated(false)
        let endedCleanly = await withTaskGroup(of: Bool.self) { group in
          group.addTask {
            do {
              for try await line in remoteClient.stream(command, host) {
                lineCount.withValue { $0 += 1 }
                // Blank lines are heartbeats.
                guard let response = try? JSONDecoder().decode(ClaudeSessionResponse.self, from: Data(line.utf8))
                else { continue }
                delivered.setValue(true)
                await send(.response(.success(response)))
              }
              return true
            } catch {
              return false
            }
          }
          group.addTask {
            var seen = lineCount.value
            while (try? await clock.sleep(for: Self.streamTimeout)) != nil {
              let count = lineCount.value
              if count == seen { break }
              seen = count
            }
            return false
          }
          let first = await group.next() ?? false
          group.cancelAll()
          return first
        }
        await send(.streamEnded(resume: endedCleanly && delivered.value))
      }
      .cancellable(id: CancelID.polling, cancelInFlight: true)
    )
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

  /// Uploads the chips that aren't on the Mac yet, one at a time, and stops at
  /// the first failure.
  private func upload(_ state: State) -> Effect<Action> {
    let host = state.host
    let surfaceID = state.surfaceID
    let waiting = state.outgoing.filter { $0.remotePath == nil }.map(\.attachment)
    return .run { send in
      for attachment in waiting {
        let id = attachment.id
        await send(.uploadProgress(id, 0))
        do {
          let path = try await attachmentClient.upload(attachment, surfaceID, host) { fraction in
            await send(.uploadProgress(id, fraction))
          }
          await send(.uploadFinished(id, path: path))
        } catch {
          await send(.uploadFailed(id, error.localizedDescription))
          return
        }
      }
      await send(.uploadsCompleted)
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
