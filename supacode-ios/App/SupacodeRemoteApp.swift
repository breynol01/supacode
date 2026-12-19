import AppIntents
import ComposableArchitecture
import SupacodeFeatures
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

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  let store: StoreOf<RemoteAppFeature>
  /// Fork (actionable pushes): one per notification action being answered.
  private var backgroundTasks: [UUID: UIBackgroundTaskIdentifier] = [:]

  override init() {
    if ReleaseSelfTest.isRequested { ReleaseSelfTest.run() }
    // First, so a crash anywhere later still leaves a trail: the unclean-exit
    // marker, breadcrumbs, and MetricKit reports of earlier crashes.
    UIDeviceInfo.capture()
    DiagnosticsStore.startSession()
    MetricKitCollector.shared.start()
    // UI tests swap in fake dependencies; must run before the store reads any.
    UITestMode.prepareIfNeeded()
    SiriRehearsal.applyLaunchArguments()  // Fork (remote voice)
    store = Store(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    }
    super.init()
    let store = store
    AppDependencyManager.shared.add(dependency: VoiceScreen { store.send(.voiceTapped) })  // Fork (remote voice)
  }

  nonisolated deinit {}

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    Self.exportPublicKey()
    // Fork (remote widget): the widget connects with the app's key and pins.
    SSHIdentity.shareWithWidget()
    HostKeyStore.shareWithWidget()
    WidgetClient.logFetches()
    let host = store.withState(\.hostConfig)
    Task { await WidgetClient.liveValue.hostChanged(host) }
    if let surfaceID = UITestMode.openSurfaceID {
      store.send(.pushTapped(RemotePushPayload(kind: .notification, worktreeID: nil, surfaceID: surfaceID)))
    }
    // Background is a clean stop; only a session that dies while active counts
    // as a crash on the next launch. A prewarm or background launch that iOS
    // reclaims never became active, so it leaves no marker.
    NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
    ) { _ in DiagnosticsStore.markBackground() }
    NotificationCenter.default.addObserver(
      forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
    ) { _ in WidgetClient.logFetches() }
    NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
    ) { _ in DiagnosticsStore.markForeground() }
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    // Fork (actionable pushes): the buttons a prompt's push can ask for.
    center.setNotificationCategories(PromptNotifications.categories)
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
    // Fork (actionable pushes): a button answers the prompt in the background;
    // only a plain tap opens the tab.
    let promptAction = RemotePromptAction(
      identifier: response.actionIdentifier,
      text: (response as? UNTextInputNotificationResponse)?.userText
    )
    let isTap = response.actionIdentifier == UNNotificationDefaultActionIdentifier
    // Fork (remote voice): Siri couldn't start a session; the words are waiting.
    let isVoiceDraft = response.notification.request.identifier == VoiceSessionClient.failureNotificationID
    nonisolated(unsafe) let completion = completionHandler
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        if isTap, isVoiceDraft { self.store.send(.voiceTapped) }
        guard let payload else { return completion() }
        if let promptAction {
          self.answer(PromptActionFeature.Request(payload: payload, action: promptAction), completion: completion)
          return
        }
        if isTap { _ = self.store.send(.pushTapped(payload)) }
        completion()
      }
    }
  }

  /// Holds the system's completion handler (and a background task) until the
  /// reducer has read the live prompt and pressed, or refused to.
  private func answer(_ request: PromptActionFeature.Request, completion: @escaping () -> Void) {
    let key = UUID()
    backgroundTasks[key] = UIApplication.shared.beginBackgroundTask(withName: "prompt-action") { [weak self] in
      self?.endBackgroundTask(key)
    }
    let task = store.send(.promptAction(.received(request)))
    nonisolated(unsafe) let completion = completion
    Task { @MainActor in
      await task.finish()
      completion()
      self.endBackgroundTask(key)
    }
  }

  private func endBackgroundTask(_ key: UUID) {
    guard let identifier = backgroundTasks.removeValue(forKey: key) else { return }
    UIApplication.shared.endBackgroundTask(identifier)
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
