import ConcurrencyExtras
import Dependencies
import Foundation
import SupacodeRemoteKit
import UIKit
import UserNotifications

/// Fork (remote voice): a spoken prompt kept on the phone until its session starts.
struct VoiceDraft: Codable, Equatable, Sendable {
  var text: String
  var projectID: String?
  /// Why the last attempt didn't start.
  var problem: String?
}

/// Fork (remote voice): what Siri and the voice screen keep on this phone.
struct VoiceSessionClient: Sendable {
  /// The projects of the last snapshot, so a name resolves without the Mac.
  var projects: @Sendable () async -> [RemoteProject]
  var saveProjects: @Sendable (_ projects: [RemoteProject]) async -> Void
  var draft: @Sendable () async -> VoiceDraft?
  /// Nil removes the draft.
  var saveDraft: @Sendable (_ draft: VoiceDraft?) async -> Void
  /// A start is under way: asks iOS for time to finish it in the background.
  var began: @Sendable () async -> UIBackgroundTaskIdentifier
  /// True when the app is in the background and nothing else is starting, so
  /// the connection should close before iOS suspends it.
  var ended: @Sendable (_ task: UIBackgroundTaskIdentifier) async -> Bool
  /// Leaving the app must not cut a start's connection.
  var isStarting: @Sendable () -> Bool
  /// After Siri: a notification that opens the voice screen with the words.
  var notifyFailure: @Sendable (_ message: String) async -> Void
}

extension VoiceSessionClient: DependencyKey {
  static let failureNotificationID = "voice-draft"
  private static let starting = LockIsolated(0)

  static let liveValue = VoiceSessionClient(
    projects: { RemoteWidgetStore.appGroup()?.read([RemoteProject].self, from: .projects) ?? [] },
    saveProjects: { _ = try? RemoteWidgetStore.appGroup()?.write($0, to: .projects) },
    draft: { RemoteWidgetStore.appGroup()?.read(VoiceDraft.self, from: .voiceDraft) },
    saveDraft: { draft in
      guard let store = RemoteWidgetStore.appGroup() else { return }
      if let draft { _ = try? store.write(draft, to: .voiceDraft) } else { store.remove(.voiceDraft) }
    },
    began: {
      starting.withValue { $0 += 1 }
      return await UIApplication.shared.beginBackgroundTask(withName: "voice-session")
    },
    ended: { task in
      let isLast = starting.withValue { count in
        count -= 1
        return count == 0
      }
      return await MainActor.run {
        UIApplication.shared.endBackgroundTask(task)
        return isLast && UIApplication.shared.applicationState == .background
      }
    },
    isStarting: { starting.value > 0 },
    notifyFailure: { message in
      let content = UNMutableNotificationContent()
      content.title = "Your session didn't start"
      content.body = message
      content.sound = .default
      try? await UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: failureNotificationID, content: content, trigger: nil))
    }
  )

  static let testValue = VoiceSessionClient(
    projects: { [] }, saveProjects: { _ in }, draft: { nil }, saveDraft: { _ in },
    began: { .invalid }, ended: { _ in false }, isStarting: { false }, notifyFailure: { _ in })
}

extension DependencyValues {
  var voiceSessionClient: VoiceSessionClient {
    get { self[VoiceSessionClient.self] }
    set { self[VoiceSessionClient.self] = newValue }
  }
}
