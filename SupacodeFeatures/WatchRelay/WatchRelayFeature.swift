import ComposableArchitecture
import Foundation
import SupacodeRemoteKit
import SupacodeWatchKit

/// Fork (watch app, issue #74 phase 2): the phone's side of the watch relay.
///
/// The watch never talks to the Mac. It asks the phone for what is waiting,
/// and the phone reads each waiting tab's screen over its own SSH connection
/// (the commands `PromptActionFeature` runs). An answer from the watch goes
/// out as a `PromptActionFeature.Request`, so it gets the same read, compare,
/// then press as a notification button.
@Reducer
public struct WatchRelayFeature {
  /// A tab with an agent waiting on the user.
  public struct Waiting: Equatable, Sendable {
    public var surfaceID: String
    public var worktreeID: String?
    public var title: String

    public init(surfaceID: String, worktreeID: String?, title: String) {
      self.surfaceID = surfaceID
      self.worktreeID = worktreeID
      self.title = title
    }
  }

  @ObservableState
  public struct State: Equatable {
    /// The waiting tabs of the last snapshot the app polled; nil before one.
    public var waiting: [Waiting]?
    /// What the watch was last told.
    public var prompts: [RemoteWatchPrompt] = []

    public init() {}
  }

  public enum Action {
    /// Listen to the watch. Sent at launch, which may be a background launch
    /// the watch caused.
    case start
    case message(RemoteWatchMessage)
    /// The app polled a snapshot: re-read the prompts if the waiting tabs changed.
    case snapshotReceived(RemoteSnapshot)
    case promptsLoaded([RemoteWatchPrompt])
    /// `PromptActionFeature` finished a request this feature handed out.
    case answered(promptID: String, PromptActionFeature.Outcome)
    case delegate(Delegate)

    @CasePathable
    public enum Delegate {
      case answer(PromptActionFeature.Request)
    }
  }

  @Dependency(\.watchRelayClient) var relay
  @Dependency(\.promptActionClient) var client
  @Dependency(\.continuousClock) var clock

  /// Claude Code redraws after a key; the next prompt is read once it has.
  public static let settleDelay: Duration = .seconds(1)

  private enum CancelID {
    case messages
    case load
  }

  public init() {}

  public var body: some ReducerOf<Self> {
    Reduce { state, action in
      switch action {
      case .start:
        return .run { [relay] send in
          for await message in relay.messages() { await send(.message(message)) }
        }
        .cancellable(id: CancelID.messages, cancelInFlight: true)

      case .message(.listRequest):
        return load(waiting: nil)

      case .message(.answer(let answer)):
        let payload = RemotePushPayload(
          kind: .awaitingInput,
          worktreeID: answer.worktreeID,
          surfaceID: answer.surfaceID,
          prompt: RemotePushPrompt(kind: answer.kind, promptID: answer.promptID, question: nil, choices: [])
        )
        return .send(
          .delegate(.answer(PromptActionFeature.Request(payload: payload, action: answer.action, origin: .watch))))

      case .message(.prompts), .message(.outcome):
        return .none

      case .snapshotReceived(let snapshot):
        let waiting = Self.waiting(in: snapshot)
        guard state.waiting != waiting else { return .none }
        state.waiting = waiting
        return load(waiting: waiting)

      case .promptsLoaded(let prompts):
        state.prompts = prompts
        return .run { [relay] _ in _ = await relay.send(.prompts(prompts)) }

      case .answered(let promptID, let outcome):
        let result: RemoteWatchOutcome.Result =
          switch outcome {
          case .sent: .sent
          case .changed: .changed
          case .failed: .failed
          case .timedOut: .timedOut
          }
        return .merge(
          .run { [relay] _ in _ = await relay.send(.outcome(RemoteWatchOutcome(promptID: promptID, result: result))) },
          load(waiting: nil, after: Self.settleDelay)
        )

      case .delegate:
        return .none
      }
    }
  }

  /// Every tab with an agent waiting, titled like its push ("worktree · agent").
  public static func waiting(in snapshot: RemoteSnapshot) -> [Waiting] {
    snapshot.repositories.flatMap(\.worktrees).flatMap { worktree in
      worktree.tabs.compactMap { tab -> Waiting? in
        guard let agent = tab.agents.first(where: { $0.activity == .awaitingInput }) else { return nil }
        return Waiting(
          surfaceID: tab.surfaceID, worktreeID: worktree.id, title: "\(worktree.name) · \(agent.displayName)")
      }
    }
  }

  /// Reads the prompt each waiting tab is on and tells the watch. Without
  /// `waiting`, the watch asked: the snapshot is read first.
  private func load(waiting: [Waiting]?, after delay: Duration? = nil) -> Effect<Action> {
    .run { [relay, client, clock] send in
      if let delay { try await clock.sleep(for: delay) }
      // The app's own polling must not cost an SSH read per tab when nobody
      // wears a watch. A request from the watch proves there is one.
      if waiting != nil, await !relay.isAvailable() { return }
      let commands = client.commands()
      // Before the reads: a push that lands while they run is newer than
      // what they saw, and must be left alone.
      let delivered = await client.deliveredPrompts()
      var tabs = waiting
      if tabs == nil {
        let output = try? await client.run(commands.snapshot())
        tabs = output.flatMap { try? RemoteCoding.decoder().decode(RemoteSnapshot.self, from: Data($0.utf8)) }
          .map(Self.waiting(in:))
      }
      guard let tabs else {
        // The Mac can't be reached: say so by sending what is known (nothing).
        await send(.promptsLoaded([]))
        return
      }
      var prompts: [RemoteWatchPrompt] = []
      var live: [String: String] = [:]
      for tab in tabs {
        guard let output = try? await client.run(commands.claudeSession(surfaceID: tab.surfaceID, since: Int.max)),
          let session = try? RemoteCoding.decoder().decode(ClaudeSessionResponse.self, from: Data(output.utf8))
        else { continue }
        let surface = tab.surfaceID.lowercased()
        let screen = ClaudeScreen(lines: session.screen ?? [])
        guard
          let prompt = RemotePushPrompt(
            surfaceID: tab.surfaceID, screen: screen, plan: session.plan, detail: .relay)
        else { continue }
        live[surface] = prompt.promptID
        prompts.append(
          RemoteWatchPrompt(
            surfaceID: tab.surfaceID,
            worktreeID: tab.worktreeID,
            title: tab.title,
            prompt: prompt,
            acceptsText: RemotePushPrompt.textChoice(in: screen) != nil && !screen.isMultiSelect
          ))
      }
      // Answered somewhere else: the tab now shows another prompt, so the
      // old one's notification goes, on the phone and the watch. A tab that
      // shows none may be mid-redraw; `PromptActionFeature` clears it once
      // the tab stops waiting.
      let stale = delivered.compactMap { payload -> String? in
        guard let promptID = payload.prompt?.promptID, let surface = payload.surfaceID?.lowercased(),
          let current = live[surface], current != promptID
        else { return nil }
        return promptID
      }
      if !stale.isEmpty { await client.removeDelivered(Set(stale)) }
      await send(.promptsLoaded(prompts))
    }
    .cancellable(id: CancelID.load, cancelInFlight: true)
  }
}
