import Dependencies
import Foundation
import SupacodeRemoteKit

/// Fork (actionable pushes): what `PromptActionFeature` needs from the app that
/// received a notification action. This target declares the interface only;
/// the app registers its `liveValue` (`extension PromptActionClient: DependencyKey`).
/// The phone runs the command lines on the Mac over SSH.
public struct PromptActionClient: Sendable {
  /// What to tell the user when nothing was pressed. Tapping it opens the tab.
  public struct Notice: Equatable, Sendable {
    public var title: String
    public var body: String
    public var payload: RemotePushPayload

    public init(title: String, body: String, payload: RemotePushPayload) {
      self.title = title
      self.body = body
      self.payload = payload
    }
  }

  /// The builder for the CLI the commands run against.
  public var commands: @Sendable () -> RemoteCommandBuilder
  /// Runs a command line and returns its stdout, trimmed.
  public var run: @Sendable (_ command: String) async throws -> String
  /// Posts a local notification.
  public var notify: @Sendable (Notice) async -> Void
  /// The payloads of the prompt notifications still in Notification Center.
  public var deliveredPrompts: @Sendable () async -> [RemotePushPayload]
  /// Removes the delivered notifications of these prompts (`promptID`).
  public var removeDelivered: @Sendable (Set<String>) async -> Void

  public init(
    commands: @escaping @Sendable () -> RemoteCommandBuilder,
    run: @escaping @Sendable (_ command: String) async throws -> String,
    notify: @escaping @Sendable (Notice) async -> Void,
    deliveredPrompts: @escaping @Sendable () async -> [RemotePushPayload],
    removeDelivered: @escaping @Sendable (Set<String>) async -> Void
  ) {
    self.commands = commands
    self.run = run
    self.notify = notify
    self.deliveredPrompts = deliveredPrompts
    self.removeDelivered = removeDelivered
  }
}

extension PromptActionClient: TestDependencyKey {
  /// Only `run` is unimplemented: the rest is quiet, so a test of another
  /// feature that happens to scope this one doesn't have to stub it.
  public static let testValue = PromptActionClient(
    commands: { RemoteCommandBuilder(cliPath: "supacode") },
    run: unimplemented("PromptActionClient.run", placeholder: ""),
    notify: { _ in },
    deliveredPrompts: { [] },
    removeDelivered: { _ in }
  )
}

extension DependencyValues {
  public var promptActionClient: PromptActionClient {
    get { self[PromptActionClient.self] }
    set { self[PromptActionClient.self] = newValue }
  }
}
