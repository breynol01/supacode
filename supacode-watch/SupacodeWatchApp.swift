import ComposableArchitecture
import SupacodeRemoteKit
import SupacodeWatchKit
import SwiftUI

/// Fork (watch app, issue #74 phase 2): Supacode on the wrist. It lists the
/// prompts agents are parked on and answers them through the iPhone, which
/// owns the SSH key and the connection to the Mac.
@main
struct SupacodeWatchApp: App {
  @State private var store = Store(initialState: WatchAppFeature.State()) {
    WatchAppFeature()
  }

  var body: some Scene {
    WindowGroup {
      WaitingListView(store: store)
    }
    // One dynamic notification interface per category the iPhone registers
    // (`RemotePushCategory.all`); the system adds that category's buttons.
    WKNotificationScene(
      controller: PromptNotificationController.self, category: RemotePushCategory.planIdentifier(approvals: 1))
    WKNotificationScene(
      controller: PromptNotificationController.self, category: RemotePushCategory.planIdentifier(approvals: 2))
    WKNotificationScene(
      controller: PromptNotificationController.self, category: RemotePushCategory.planIdentifier(approvals: 3))
    WKNotificationScene(
      controller: PromptNotificationController.self, category: RemotePushCategory.planIdentifier(approvals: 4))
    WKNotificationScene(controller: PromptNotificationController.self, category: RemotePushCategory.choice(2))
    WKNotificationScene(controller: PromptNotificationController.self, category: RemotePushCategory.choice(3))
    WKNotificationScene(controller: PromptNotificationController.self, category: RemotePushCategory.choice(4))
    WKNotificationScene(controller: PromptNotificationController.self, category: RemotePushCategory.permission)
  }
}
