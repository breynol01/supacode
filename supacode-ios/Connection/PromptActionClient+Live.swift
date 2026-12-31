import Dependencies
import Foundation
import Sharing
import SupacodeFeatures
import SupacodeRemoteKit
import UserNotifications

/// Fork (actionable pushes): the phone answers a prompt over the existing SSH
/// connection and talks to Notification Center itself.
extension PromptActionClient: @retroactive DependencyKey {
  public static let liveValue = PromptActionClient(
    commands: {
      @Shared(.hostConfig) var host
      return host.commands
    },
    run: { command in
      @Dependency(\.remoteClient) var remoteClient
      @Shared(.hostConfig) var host
      // A notification action has about 30 seconds in the background and
      // usually starts with a fresh SSH dial: keep the real numbers.
      let clock = ContinuousClock()
      let started = clock.now
      defer { DiagnosticsStore.log("prompt-action", "round trip took \(started.duration(to: clock.now))") }
      // The app is usually in the background here, with dials suspended (#150).
      return try await remoteClient.runInBackground(command, host)
    },
    notify: { notice in
      let content = UNMutableNotificationContent()
      content.title = notice.title
      content.body = notice.body
      content.sound = .default
      if let worktreeID = notice.payload.worktreeID { content.threadIdentifier = worktreeID }
      if let data = try? JSONEncoder().encode(notice.payload),
        let object = try? JSONSerialization.jsonObject(with: data)
      {
        content.userInfo = [RemoteProtocol.pushPayloadKey: object]
      }
      let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
      try? await UNUserNotificationCenter.current().add(request)
    },
    deliveredPrompts: { await PromptNotifications.delivered().map(\.payload) },
    removeDelivered: { promptIDs in
      let identifiers = await PromptNotifications.delivered()
        .filter { promptIDs.contains($0.promptID) }
        .map(\.identifier)
      guard !identifiers.isEmpty else { return }
      UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }
  )
}

nonisolated enum PromptNotifications {
  struct Delivered: Sendable {
    var identifier: String
    var promptID: String
    var payload: RemotePushPayload
  }

  /// The prompt notifications still in Notification Center.
  static func delivered() async -> [Delivered] {
    await UNUserNotificationCenter.current().deliveredNotifications().compactMap { notification in
      let request = notification.request
      guard let payload = AppDelegate.payload(from: request.content.userInfo),
        let promptID = payload.prompt?.promptID
      else { return nil }
      return Delivered(identifier: request.identifier, promptID: promptID, payload: payload)
    }
  }

  /// The buttons, registered once at launch: a push picks its set by `aps.category`.
  static var categories: Set<UNNotificationCategory> {
    Set(
      RemotePushCategory.all.map { category in
        UNNotificationCategory(
          identifier: category.identifier,
          actions: category.actions.map(action),
          intentIdentifiers: []
        )
      })
  }

  /// Every button answers in the background, and only on an unlocked device:
  /// approving a plan or a permission from a locked phone would be too easy.
  private static func action(_ action: RemotePushCategory.Action) -> UNNotificationAction {
    var options: UNNotificationActionOptions = [.authenticationRequired]
    if action.isDestructive { options.insert(.destructive) }
    guard action.isTextInput else {
      return UNNotificationAction(identifier: action.identifier, title: action.title, options: options)
    }
    return UNTextInputNotificationAction(
      identifier: action.identifier,
      title: action.title,
      options: options,
      textInputButtonTitle: "Send",
      textInputPlaceholder: ""
    )
  }
}
