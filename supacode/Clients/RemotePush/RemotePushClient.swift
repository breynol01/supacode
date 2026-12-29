import CoreGraphics
import Dependencies
import Foundation
import Sharing
import SupacodeRemoteKit
import SupacodeSettingsShared

/// Sends APNs pushes to the Supacode Remote companion straight from the Mac,
/// using the `.p8` token key in the Keychain. No relay server: the Mac talks to
/// `api.push.apple.com` itself, so pushes work wherever the phone is, but only
/// while the Mac is awake.
nonisolated struct RemotePushClient: Sendable {
  /// One surface's agent state after a presence change, resolved to display names.
  struct SurfaceUpdate: Equatable, Sendable {
    var surfaceID: UUID
    /// Most urgent activity on the surface; nil when no agent record remains.
    var activity: RemoteAgent.Activity?
    var agentName: String?
    /// The headline agent is Claude Code, whose prompts the push can carry.
    var runsClaude = false
    var worktreeID: String?
    var worktreeName: String?
    var repositoryName: String?
  }

  struct TerminalNotification: Equatable, Sendable {
    var surfaceID: UUID
    var title: String
    var body: String
    var worktreeID: String?
    var worktreeName: String?
  }

  /// Fork (remote send): `supacode remote send` stored a file for a tab.
  struct AttachmentSent: Equatable, Sendable {
    var surfaceID: UUID
    var name: String
    var mime: String
    var caption: String?
    var agentName: String?
    var worktreeID: String?
    var worktreeName: String?
  }

  struct PushError: Error, Equatable, Sendable {
    var message: String
  }

  /// Feed presence changes; the client decides whether any warrants a push.
  var presenceChanged: @Sendable ([SurfaceUpdate]) async -> Void
  /// Mirror a terminal notification the Mac just showed (or would have).
  var terminalNotification: @Sendable (TerminalNotification) async -> Void
  /// Fork (remote send): tells the phone a file arrived in a tab's chat.
  var attachmentSent: @Sendable (AttachmentSent) async -> Void
  /// Sends a test push to every registered device; returns how many accepted it.
  var sendTest: @Sendable () async -> Result<Int, PushError>
}

nonisolated extension RemotePushClient: DependencyKey {
  static let liveValue: RemotePushClient = {
    let service = RemotePushService()
    return RemotePushClient(
      presenceChanged: { await service.presenceChanged($0) },
      terminalNotification: { await service.terminalNotification($0) },
      attachmentSent: { await service.attachmentSent($0) },
      sendTest: { await service.sendTest() }
    )
  }()

  /// No-op: the test host is the live app, so a real client would leak pushes
  /// (and Keychain reads) out of unrelated tests.
  static let testValue = RemotePushClient(
    presenceChanged: { _ in },
    terminalNotification: { _ in },
    attachmentSent: { _ in },
    sendTest: { .failure(PushError(message: "Remote push is disabled in tests.")) }
  )
}

nonisolated extension DependencyValues {
  var remotePushClient: RemotePushClient {
    get { self[RemotePushClient.self] }
    set { self[RemotePushClient.self] = newValue }
  }
}

// MARK: - Alerts.

/// Pure, so tests can check that the tapped surface survives into the payload
/// (the companion opens exactly that tab).
nonisolated extension RemotePushClient {
  static func alert(
    for kind: RemotePushPayload.Kind,
    update: SurfaceUpdate,
    prompt: RemotePushPrompt? = nil
  ) -> APNsRequestBuilder.Alert {
    let agent = update.agentName ?? "Agent"
    let place = [update.repositoryName, update.worktreeName].compactMap { $0 }.joined(separator: " › ")
    if kind == .awaitingInput, let prompt {
      // The body is the prompt itself, so the agent moves up into the title.
      return APNsRequestBuilder.Alert(
        title: place.isEmpty ? agent : "\(place) · \(agent)",
        body: prompt.alertBody,
        payload: RemotePushPayload(
          kind: kind, worktreeID: update.worktreeID, surfaceID: update.surfaceID.uuidString, prompt: prompt),
        threadID: update.worktreeID
      )
    }
    let body: String
    switch kind {
    case .awaitingInput: body = "\(agent) is waiting for you."
    case .finished: body = "\(agent) finished."
    case .error: body = "\(agent) hit an error."
    case .notification, .test: body = agent
    }
    return APNsRequestBuilder.Alert(
      title: place.isEmpty ? "Supacode" : place,
      body: body,
      payload: RemotePushPayload(kind: kind, worktreeID: update.worktreeID, surfaceID: update.surfaceID.uuidString),
      threadID: update.worktreeID
    )
  }

  /// An agent's own "needs your input" notification can beat the presence
  /// change to the per-surface send slot, so it carries the prompt as well.
  static func alert(
    for notification: TerminalNotification,
    prompt: RemotePushPrompt? = nil
  ) -> APNsRequestBuilder.Alert {
    let title = notification.worktreeName.map { "\($0): \(notification.title)" } ?? notification.title
    return APNsRequestBuilder.Alert(
      title: title,
      body: prompt?.alertBody ?? notification.body,
      payload: RemotePushPayload(
        kind: .notification, worktreeID: notification.worktreeID,
        surfaceID: notification.surfaceID.uuidString, prompt: prompt),
      threadID: notification.worktreeID
    )
  }
}

// MARK: - Prompts.

/// Fork (actionable pushes): reads the prompt a tab is parked on with the
/// app's own bundled CLI (`supacode remote claude`), the command the phone
/// runs over SSH, so both ends parse the same screen the same way.
nonisolated enum RemotePushPromptReader {
  /// The `blocked` report can land before Claude Code has drawn its prompt.
  static let attempts = 3
  static let retryDelay: Duration = .milliseconds(400)

  static func read(surfaceID: UUID, attempts: Int = Self.attempts) async -> RemotePushPrompt? {
    let surface = surfaceID.uuidString
    // `--since` past the end: the screen and the plan, no transcript lines.
    let command = RemoteCommandBuilder(cliPath: SidePanelCLI.path).claudeSession(surfaceID: surface, since: Int.max)
    for attempt in 0..<attempts {
      if attempt > 0 { try? await Task.sleep(for: retryDelay) }
      guard let output = try? await SidePanelCLI.run(command),
        let session = try? RemoteCoding.decoder().decode(ClaudeSessionResponse.self, from: Data(output.utf8))
      else { continue }
      let screen = ClaudeScreen(lines: session.screen ?? [])
      if let prompt = RemotePushPrompt(surfaceID: surface, screen: screen, plan: session.plan) { return prompt }
    }
    return nil
  }
}

// MARK: - Attachments.

nonisolated extension RemotePushClient {
  /// "Claude sent a photo: Grid editor". Pure, for tests.
  static func alert(for sent: AttachmentSent) -> APNsRequestBuilder.Alert {
    let agent = sent.agentName ?? "Your Mac"
    let what = sent.mime.hasPrefix("image/") ? "a photo" : "“\(sent.name)”"
    let caption = sent.caption.flatMap { $0.isEmpty ? nil : $0 }
    return APNsRequestBuilder.Alert(
      title: sent.worktreeName ?? "Supacode",
      body: "\(agent) sent \(what)" + (caption.map { ": \($0)" } ?? "."),
      payload: RemotePushPayload(
        kind: .notification, worktreeID: sent.worktreeID, surfaceID: sent.surfaceID.uuidString),
      threadID: sent.worktreeID
    )
  }
}

// MARK: - Live service.

private actor RemotePushService {
  private static let logger = SupaLogger("RemotePush")

  private var tracker = RemotePushTracker()
  private struct CachedJWT {
    let token: String
    let issuedAt: Date
    let keyID: String
    let teamID: String
  }

  private var cachedJWT: CachedJWT?
  private let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    return URLSession(configuration: configuration)
  }()

  /// Fork (remote widget).
  private lazy var nudger = WidgetNudger { [weak self] in await self?.nudgeWidgets() }

  func presenceChanged(_ updates: [RemotePushClient.SurfaceUpdate]) async {
    await noteWidgetChanges(updates)
    for update in updates {
      guard let kind = tracker.transition(surfaceID: update.surfaceID, current: update.activity) else { continue }
      // Claim the send slot before the prompt read suspends, so the agent's
      // own notification for the same event can't slip in ahead (#14).
      guard claim(kind: kind, surfaceID: update.surfaceID) else { continue }
      var prompt: RemotePushPrompt?
      if kind == .awaitingInput, update.runsClaude, Self.wantsPromptContent {
        prompt = await RemotePushPromptReader.read(surfaceID: update.surfaceID)
      }
      await post(RemotePushClient.alert(for: kind, update: update, prompt: prompt))
    }
  }

  func terminalNotification(_ notification: RemotePushClient.TerminalNotification) async {
    guard claim(kind: .notification, surfaceID: notification.surfaceID) else { return }
    var prompt: RemotePushPrompt?
    if Self.wantsPromptContent {
      prompt = await RemotePushPromptReader.read(surfaceID: notification.surfaceID, attempts: 1)
    }
    await post(RemotePushClient.alert(for: notification, prompt: prompt))
  }

  private static var wantsPromptContent: Bool {
    @Shared(.remoteSettings) var settings
    return settings.wantsPromptContent
  }

  /// Someone asked for this file, so it skips the per-surface dedupe, and it
  /// claims the slot so a "finished" push right after it doesn't buzz again.
  func attachmentSent(_ sent: RemotePushClient.AttachmentSent) async {
    await deliver(RemotePushClient.alert(for: sent), surfaceID: sent.surfaceID, deduplicate: false)
  }

  func sendTest() async -> Result<Int, RemotePushClient.PushError> {
    let alert = APNsRequestBuilder.Alert(
      title: "Supacode Remote",
      body: "Test push from your Mac.",
      payload: RemotePushPayload(kind: .test, worktreeID: nil, surfaceID: nil),
      threadID: nil
    )
    return await send(alert, ignoringAwayRule: true)
  }

  // MARK: Widget.

  /// Before the alerts: reading a prompt suspends, and the times must not wait.
  private func noteWidgetChanges(_ updates: [RemotePushClient.SurfaceUpdate]) async {
    let now = Date()
    let changed = updates.filter { update in
      RemoteActivityClock.recordShared(surfaceID: update.surfaceID, activity: update.activity, now: now)
    }
    @Shared(.remoteSettings) var settings
    guard !changed.isEmpty, settings.pushEnabled, !settings.widgetDevices.isEmpty else { return }
    await nudger.changed(needsYou: changed.contains { $0.activity.map(WidgetSummary.State.init)?.needsYou == true })
  }

  /// Ignores the away rule and the per-alert switches: it makes no sound.
  private func nudgeWidgets() async {
    @Shared(.remoteSettings) var settings
    let result = await send(to: .widget, body: APNsRequestBuilder.widgetBody, settings: settings)
    if case .failure(let error) = result {
      Self.logger.warning("Widget refresh push failed: \(error.message)")
    }
  }

  // MARK: Delivery.

  private func deliver(_ alert: APNsRequestBuilder.Alert, surfaceID: UUID, deduplicate: Bool = true) async {
    guard claim(kind: alert.payload.kind, surfaceID: surfaceID, deduplicate: deduplicate) else { return }
    await post(alert)
  }

  /// Whether a push of `kind` may go out for the surface now; takes its slot.
  private func claim(kind: RemotePushPayload.Kind, surfaceID: UUID, deduplicate: Bool = true) -> Bool {
    @Shared(.remoteSettings) var settings
    guard settings.pushEnabled, settings.wantsPush(for: kind) else { return false }
    let claimed = tracker.claimSend(surfaceID: surfaceID, now: Date())
    return claimed || !deduplicate
  }

  private func post(_ alert: APNsRequestBuilder.Alert) async {
    if case .failure(let error) = await send(alert, ignoringAwayRule: false) {
      Self.logger.warning("Remote push failed: \(error.message)")
    }
  }

  private func send(_ alert: APNsRequestBuilder.Alert, ignoringAwayRule: Bool) async -> Result<
    Int, RemotePushClient.PushError
  > {
    @Shared(.remoteSettings) var settings
    let snapshot = settings
    let body: Data
    do {
      body = try APNsRequestBuilder.body(for: alert)
    } catch {
      return .failure(.init(message: "Could not encode the push payload."))
    }
    if !ignoringAwayRule, snapshot.onlyWhenAway, !Self.isAway(afterMinutes: snapshot.awayAfterMinutes) {
      return .success(0)
    }
    return await send(to: .alert, body: body, settings: snapshot)
  }

  /// Sends `body` to every device registered for `target`.
  private func send(to target: RemotePushTarget, body: Data, settings snapshot: RemoteSettings) async -> Result<
    Int, RemotePushClient.PushError
  > {
    let devices = snapshot[keyPath: RemoteSettings.list(for: target)]
    guard snapshot.credentials.isComplete else {
      return .failure(.init(message: "Set the Team ID, Key ID and companion bundle ID in Settings → Remote Access."))
    }
    guard !devices.isEmpty else {
      return .failure(.init(message: "No devices registered. Open Supacode Remote on your iPhone or iPad once."))
    }
    guard let pem = RemotePushKeychain.load() else {
      return .failure(.init(message: "No APNs key in the Keychain. Import your .p8 in Settings → Remote Access."))
    }
    let jwt: String
    do {
      jwt = try providerToken(credentials: snapshot.credentials, pem: pem)
    } catch {
      return .failure(.init(message: "The stored APNs key could not sign a token. Re-import the .p8."))
    }
    let headers =
      switch target {
      case .alert: APNsRequestBuilder.headers(credentials: snapshot.credentials, jwt: jwt)
      case .widget: APNsRequestBuilder.widgetHeaders(credentials: snapshot.credentials, jwt: jwt)
      }

    var delivered = 0
    var lastFailure: String?
    var deadTokens: [String] = []
    for device in devices {
      var request = URLRequest(url: APNsRequestBuilder.url(environment: device.environment, deviceToken: device.token))
      request.httpMethod = "POST"
      request.httpBody = body
      for (field, value) in headers {
        request.setValue(value, forHTTPHeaderField: field)
      }
      do {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 {
          delivered += 1
          continue
        }
        let reason = Self.reason(from: data)
        if APNsRequestBuilder.isUnregistered(status: status, reason: reason) {
          deadTokens.append(device.token)
        }
        if status == 403 { cachedJWT = nil }
        lastFailure = "APNs \(status) \(reason ?? "") for \(device.name)"
      } catch {
        lastFailure = "Could not reach APNs: \(error.localizedDescription)"
      }
    }
    if !deadTokens.isEmpty {
      @Shared(.remoteSettings) var settings
      $settings.withLock { value in
        for token in deadTokens { value.removeDevice(token: token, for: target) }
      }
      Self.logger.info("Dropped \(deadTokens.count) unregistered remote device(s).")
    }
    if delivered == 0, let lastFailure {
      return .failure(.init(message: lastFailure))
    }
    return .success(delivered)
  }

  private func providerToken(credentials: APNsRequestBuilder.Credentials, pem: String) throws -> String {
    let now = Date()
    if let cachedJWT,
      cachedJWT.keyID == credentials.keyID,
      cachedJWT.teamID == credentials.teamID,
      now.timeIntervalSince(cachedJWT.issuedAt) < APNsRequestBuilder.tokenLifetime
    {
      return cachedJWT.token
    }
    let token = try APNsRequestBuilder.jwt(credentials: credentials, pem: pem, issuedAt: now)
    cachedJWT = CachedJWT(token: token, issuedAt: now, keyID: credentials.keyID, teamID: credentials.teamID)
    return token
  }

  // MARK: Helpers.

  static func reason(from data: Data) -> String? {
    (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reason"] as? String
  }

  /// No keyboard/mouse input for `afterMinutes`, or the session's screen is locked.
  static func isAway(afterMinutes: Int) -> Bool {
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
      session["CGSSessionScreenIsLocked"] as? Bool == true
    {
      return true
    }
    guard let anyInput = CGEventType(rawValue: UInt32.max) else { return false }
    let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    return idle >= Double(max(afterMinutes, 0) * 60)
  }
}
