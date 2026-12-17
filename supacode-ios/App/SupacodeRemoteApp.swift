import ComposableArchitecture
import SupacodeRemoteKit
import SwiftUI
import UIKit
import UserNotifications

@main
struct SupacodeRemoteApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

  var body: some Scene {
    WindowGroup {
      RemoteRootView(store: appDelegate.store)
        .emailDraftOpening()
    }
  }
}

/// Which APNs gateway the Mac must use for this build's device token.
enum PushEnvironment {
  static var current: RemotePushEnvironment {
    #if DEBUG
      .sandbox
    #else
      // TestFlight and App Store builds are signed for production APNs.
      .production
    #endif
  }

  /// `UIDevice.name` is generic without a special entitlement, so use the model.
  @MainActor static var deviceName: String {
    "\(UIDevice.current.model) · Supacode Remote"
  }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  let store: StoreOf<RemoteAppFeature>

  override init() {
    if ReleaseSelfTest.isRequested { ReleaseSelfTest.run() }
    // First, so a crash anywhere later still leaves a trail: the unclean-exit
    // marker, breadcrumbs, and MetricKit reports of earlier crashes.
    UIDeviceInfo.capture()
    DiagnosticsStore.startSession()
    MetricKitCollector.shared.start()
    // UI tests swap in fake dependencies; must run before the store reads any.
    UITestMode.prepareIfNeeded()
    store = Store(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    }
    super.init()
  }

  nonisolated deinit {}

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    Self.exportPublicKey()
    if let surfaceID = UITestMode.openSurfaceID {
      store.send(.pushTapped(RemotePushPayload(kind: .notification, worktreeID: nil, surfaceID: surfaceID)))
    }
    // Background is a clean stop; only a session that dies in the foreground
    // counts as a crash on the next launch.
    NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
    ) { _ in DiagnosticsStore.markBackground() }
    NotificationCenter.default.addObserver(
      forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
    ) { _ in DiagnosticsStore.markForeground() }
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    // The permission alert would block UI tests.
    guard !UITestMode.skipsNotificationPrompt else { return true }
    Task {
      let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
      if granted { application.registerForRemoteNotifications() }
    }
    return true
  }

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    let token = deviceToken.map { String(format: "%02x", $0) }.joined()
    let result = "Registered with APNs (\(PushEnvironment.current.rawValue))."
    PushDiagnostics.lastResult.setValue(result)
    DiagnosticsStore.log("push", result)
    store.send(.pushTokenReceived(token: token, deviceName: PushEnvironment.deviceName))
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
    // Push stays off; everything else works. Usually a missing aps-environment entitlement.
    let result = "Failed to register with APNs: \(error.localizedDescription)"
    PushDiagnostics.lastResult.setValue(result)
    DiagnosticsStore.log("push", result)
  }

  // The completion-handler variants, finished on the main thread. The `async` variants
  // return on a cooperative-pool thread, so UIKit runs its completion off main and
  // aborts in `_performBlockAfterCATransactionCommitSynchronizes` when a tap launches the app.

  // Show pushes while the app is open too; the dashboard may be on another worktree.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    nonisolated(unsafe) let completion = completionHandler
    DispatchQueue.main.async { completion([.banner, .sound, .list]) }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let payload = Self.payload(from: response.notification.request.content.userInfo)
    nonisolated(unsafe) let completion = completionHandler
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        if let payload { _ = self.store.send(.pushTapped(payload)) }
        completion()
      }
    }
  }

  /// Writes this device's public key to `Documents/device-public-key.txt`, so a
  /// cable-connected Mac can pair without the clipboard:
  /// `xcrun devicectl device copy from --domain-type appDataContainer …`.
  /// Public by definition; the private key stays in the keychain or enclave.
  nonisolated static func exportPublicKey() {
    guard let key = try? SSHIdentity.loadOrCreate().openSSHPublicKey,
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return }
    try? Data((key + "\n").utf8).write(to: documents.appending(path: "device-public-key.txt"), options: .atomic)
  }

  nonisolated static func payload(from userInfo: [AnyHashable: Any]) -> RemotePushPayload? {
    guard let raw = userInfo[RemoteProtocol.pushPayloadKey],
      JSONSerialization.isValidJSONObject(raw),
      let data = try? JSONSerialization.data(withJSONObject: raw)
    else { return nil }
    return try? JSONDecoder().decode(RemotePushPayload.self, from: data)
  }
}
