import Foundation

/// Fork (watch app, issue #74 phase 2): what the watch and the phone say to
/// each other over WatchConnectivity. The watch holds no SSH key: it asks the
/// phone, and the phone answers over its own connection to the Mac.

/// A prompt some tab is parked on, as the watch lists it.
public struct RemoteWatchPrompt: Codable, Equatable, Identifiable, Sendable {
  public var surfaceID: String
  public var worktreeID: String?
  /// Worktree and agent, as in the push's title.
  public var title: String
  public var prompt: RemotePushPrompt
  /// The live screen has a place for typed text ("Type something", or a
  /// plan's "No, keep planning").
  public var acceptsText: Bool

  public var id: String { prompt.promptID }

  public init(surfaceID: String, worktreeID: String?, title: String, prompt: RemotePushPrompt, acceptsText: Bool) {
    self.surfaceID = surfaceID
    self.worktreeID = worktreeID
    self.title = title
    self.prompt = prompt
    self.acceptsText = acceptsText
  }
}

/// The watch asks the phone to answer. The phone reads the live screen and
/// presses only while `promptID` is still the prompt on it.
public struct RemoteWatchAnswer: Codable, Equatable, Sendable {
  public var surfaceID: String
  public var worktreeID: String?
  public var promptID: String
  public var kind: RemotePushPrompt.Kind
  public var action: RemotePromptAction

  public init(
    surfaceID: String,
    worktreeID: String?,
    promptID: String,
    kind: RemotePushPrompt.Kind,
    action: RemotePromptAction
  ) {
    self.surfaceID = surfaceID
    self.worktreeID = worktreeID
    self.promptID = promptID
    self.kind = kind
    self.action = action
  }
}

public struct RemoteWatchOutcome: Codable, Equatable, Sendable {
  public enum Result: String, Codable, Sendable {
    case sent
    /// The prompt on screen is no longer the one the watch showed.
    case changed
    case failed
    case timedOut
  }

  public var promptID: String
  public var result: Result

  public init(promptID: String, result: Result) {
    self.promptID = promptID
    self.result = result
  }
}

public enum RemoteWatchMessage: Codable, Equatable, Sendable {
  /// Watch → phone: read what is waiting now.
  case listRequest
  /// Phone → watch: every pending prompt, across worktrees.
  case prompts([RemoteWatchPrompt])
  /// Watch → phone.
  case answer(RemoteWatchAnswer)
  /// Phone → watch.
  case outcome(RemoteWatchOutcome)

  static let dictionaryKey = "supacodeWatch"

  /// WatchConnectivity carries property lists: the message rides as JSON data.
  public var dictionary: [String: Any] {
    guard let data = try? JSONEncoder().encode(self) else { return [:] }
    return [Self.dictionaryKey: data]
  }

  public init?(dictionary: [String: Any]) {
    guard let data = dictionary[Self.dictionaryKey] as? Data,
      let message = try? JSONDecoder().decode(Self.self, from: data)
    else { return nil }
    self = message
  }
}
