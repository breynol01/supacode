import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Fork (actionable pushes): answers an agent's prompt from a notification
/// button (iPhone, or the paired watch that mirrors it).
///
/// A push can be minutes old, so nothing is typed on its word: the live
/// screen is read first (`supacode remote claude`), and a key goes out only
/// while the same prompt (`promptID`) is still up. Anything else posts a
/// notice that opens the tab, and presses nothing.
@Reducer
public struct PromptActionFeature {
  @ObservableState
  public struct State: Equatable {
    /// Prompts being answered right now (`promptID`); a second tap is dropped.
    public var inFlight: Set<String> = []
    /// Surfaces with an agent waiting on the user, as of the last snapshot.
    public var awaitingSurfaceIDs: Set<String>?

    public init() {}
  }

  public struct Request: Equatable, Sendable {
    /// Who asked. A notification button has nowhere to show a miss, so it
    /// gets a notice; the watch app shows the outcome itself.
    public enum Origin: Equatable, Sendable {
      case notification
      case watch
    }

    public var payload: RemotePushPayload
    public var action: RemotePromptAction
    public var origin: Origin

    public init(payload: RemotePushPayload, action: RemotePromptAction, origin: Origin = .notification) {
      self.payload = payload
      self.action = action
      self.origin = origin
    }
  }

  public enum Outcome: Equatable, Sendable {
    case sent
    /// The prompt on screen is no longer the pushed one.
    case changed
    case failed(String)
    case timedOut
  }

  public enum Action {
    /// A notification button was tapped.
    case received(Request)
    case finished(Request, Outcome)
    case timedOut(Request)
    /// A fresh snapshot: a prompt whose surface stopped waiting was answered
    /// somewhere else, so its notification goes.
    case awaitingSurfacesChanged(Set<String>)
  }

  @Dependency(\.promptActionClient) var client
  @Dependency(\.continuousClock) var clock

  /// iOS gives a notification action about 30 seconds in the background.
  /// Past this the read is abandoned, so a late answer can't land unseen.
  public static let timeout: Duration = .seconds(20)
  /// Between picking a free-text choice and typing into its field.
  public static let stepDelay: Duration = .milliseconds(300)

  public static let changedTitle = "Prompt changed"
  public static let failedTitle = "Couldn't answer from here"
  public static let openBody = "Open Supacode to answer."

  private enum CancelID: Hashable {
    case work(String)
    case timeout(String)
  }

  public init() {}

  public var body: some ReducerOf<Self> {
    Reduce { state, action in
      switch action {
      case .received(let request):
        guard let prompt = request.payload.prompt, let surfaceID = request.payload.surfaceID,
          !state.inFlight.contains(prompt.promptID)
        else { return .none }
        state.inFlight.insert(prompt.promptID)
        let commands = client.commands()
        return .merge(
          .run { [client, clock] send in
            let outcome: Outcome
            do {
              let (output, readTook) = try await Self.timed(clock) {
                try await client.run(commands.claudeSession(surfaceID: surfaceID, since: Int.max))
              }
              let session = try RemoteCoding.decoder().decode(ClaudeSessionResponse.self, from: Data(output.utf8))
              let screen = ClaudeScreen(lines: session.screen ?? [])
              if RemotePushPrompt.promptID(surfaceID: surfaceID, screen: screen) == prompt.promptID,
                let steps = request.action.steps(on: screen, kind: prompt.kind)
              {
                // Measured, not guessed: each step is one more trip like the
                // read. If they won't fit in the window, press none of them
                // rather than stop halfway (a choice picked, its text unsent).
                guard Self.fits(readTook: readTook, steps: steps.count) else {
                  await send(.finished(request, .timedOut))
                  return
                }
                for (index, step) in steps.enumerated() {
                  if index > 0 { try await clock.sleep(for: Self.stepDelay) }
                  switch step {
                  case .key(let key):
                    _ = try await client.run(commands.claudeKey(surfaceID: surfaceID, key: key))
                  case .text(let text):
                    _ = try await client.run(commands.claudeInput(surfaceID: surfaceID, text: text))
                  }
                }
                outcome = .sent
              } else {
                outcome = .changed
              }
            } catch {
              outcome = .failed(error.localizedDescription)
            }
            await send(.finished(request, outcome))
          }
          .cancellable(id: CancelID.work(prompt.promptID), cancelInFlight: true),
          .run { [clock] send in
            try await clock.sleep(for: Self.timeout)
            await send(.timedOut(request))
          }
          .cancellable(id: CancelID.timeout(prompt.promptID), cancelInFlight: true)
        )

      case .finished(let request, let outcome):
        guard let promptID = request.payload.prompt?.promptID, state.inFlight.contains(promptID) else {
          return .none
        }
        state.inFlight.remove(promptID)
        return .merge(.cancel(id: CancelID.timeout(promptID)), report(request, outcome))

      case .timedOut(let request):
        guard let promptID = request.payload.prompt?.promptID, state.inFlight.contains(promptID) else {
          return .none
        }
        state.inFlight.remove(promptID)
        return .merge(.cancel(id: CancelID.work(promptID)), report(request, .timedOut))

      case .awaitingSurfacesChanged(let surfaces):
        let waiting = Set(surfaces.map { $0.lowercased() })
        guard state.awaitingSurfaceIDs != waiting else { return .none }
        state.awaitingSurfaceIDs = waiting
        return .run { [client] _ in
          let answered = await client.deliveredPrompts().compactMap { payload -> String? in
            guard let surfaceID = payload.surfaceID, !waiting.contains(surfaceID.lowercased()) else { return nil }
            return payload.prompt?.promptID
          }
          if !answered.isEmpty { await client.removeDelivered(Set(answered)) }
        }
      }
    }
  }

  /// The notice for an action that pressed nothing, or nil when it went through.
  public static func notice(for outcome: Outcome, payload: RemotePushPayload) -> PromptActionClient.Notice? {
    let title: String
    switch outcome {
    case .sent: return nil
    case .changed: title = changedTitle
    case .failed, .timedOut: title = failedTitle
    }
    return PromptActionClient.Notice(
      title: title,
      body: openBody,
      // No prompt: the notice has no buttons, and a tap opens the tab.
      payload: RemotePushPayload(kind: .awaitingInput, worktreeID: payload.worktreeID, surfaceID: payload.surfaceID)
    )
  }

  /// Whether `steps` more round trips still end inside `timeout`, going by
  /// how long the read just took.
  public static func fits(readTook: Duration, steps: Int) -> Bool {
    readTook + readTook * steps + stepDelay * max(steps - 1, 0) <= timeout
  }

  private static func timed<C: Clock<Duration>, Value: Sendable>(
    _ clock: C,
    _ work: @Sendable () async throws -> Value
  ) async throws -> (Value, Duration) {
    let started = clock.now
    let value = try await work()
    return (value, started.duration(to: clock.now))
  }

  private func report(_ request: Request, _ outcome: Outcome) -> Effect<Action> {
    .run { [client] _ in
      let payload = request.payload
      if let promptID = payload.prompt?.promptID { await client.removeDelivered([promptID]) }
      guard request.origin == .notification else { return }
      if let notice = Self.notice(for: outcome, payload: payload) { await client.notify(notice) }
    }
  }
}
