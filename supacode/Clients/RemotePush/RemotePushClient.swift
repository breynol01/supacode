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

  struct PushError: Error, Equatable, Sendable {
    var message: String
  }

  /// Feed presence changes; the client decides whether any warrants a push.
  var presenceChanged: @Sendable ([SurfaceUpdate]) async -> Void
  /// Mirror a terminal notification the Mac just showed (or would have).
  var terminalNotification: @Sendable (TerminalNotification) async -> Void
  /// Sends a test push to every registered device; returns how many accepted it.
  var sendTest: @Sendable () async -> Result<Int, PushError>
}

nonisolated extension RemotePushClient: DependencyKey {
  static let liveValue: RemotePushClient = {
    let service = RemotePushService()
    return RemotePushClient(
      presenceChanged: { await service.presenceChanged($0) },
      terminalNotification: { await service.terminalNotification($0) },
      sendTest: { await service.sendTest() }
    )
  }()

  /// No-op: the test host is the live app, so a real client would leak pushes
  /// (and Keychain reads) out of unrelated tests.
  static let testValue = RemotePushClient(
    presenceChanged: { _ in },
    terminalNotification: { _ in },
    sendTest: { .failure(PushError(message: "Remote push is disabled in tests.")) }
  )
}

nonisolated extension DependencyValues {
  var remotePushClient: RemotePushClient {
    get { self[RemotePushClient.self] }
    set { self[RemotePushClient.self] = newValue }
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

  func presenceChanged(_ updates: [RemotePushClient.SurfaceUpdate]) async {
    for update in updates {
      guard let kind = tracker.transition(surfaceID: update.surfaceID, current: update.activity) else { continue }
      let alert = Self.alert(for: kind, update: update)
      await deliver(alert, surfaceID: update.surfaceID)
    }
  }

  func terminalNotification(_ notification: RemotePushClient.TerminalNotification) async {
    // A surface with a known agent already gets the agent-activity push for this
    // event, and Claude Code re-sends "waiting for your input" a minute later,
    // outside the dedupe window. Prefer the agent push and drop the forward (#14),
    // unless the user turned agent prompt pushes off and relies on this one.
    @Shared(.remoteSettings) var settings
    if settings.pushOnAwaitingInput, tracker.hasAgent(surfaceID: notification.surfaceID) { return }
    let title = notification.worktreeName.map { "\($0): \(notification.title)" } ?? notification.title
    let alert = APNsRequestBuilder.Alert(
      title: title,
      body: notification.body,
      payload: RemotePushPayload(
        kind: .notification, worktreeID: notification.worktreeID,
        surfaceID: notification.surfaceID.uuidString),
      threadID: notification.worktreeID
    )
    await deliver(alert, surfaceID: notification.surfaceID)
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

  // MARK: Delivery.

  private func deliver(_ alert: APNsRequestBuilder.Alert, surfaceID: UUID) async {
    @Shared(.remoteSettings) var settings
    guard settings.pushEnabled, settings.wantsPush(for: alert.payload.kind) else { return }
    guard tracker.claimSend(surfaceID: surfaceID, kind: alert.payload.kind, now: Date()) else { return }
    if case .failure(let error) = await send(alert, ignoringAwayRule: false) {
      Self.logger.warning("Remote push failed: \(error.message)")
    }
  }

  private func send(_ alert: APNsRequestBuilder.Alert, ignoringAwayRule: Bool) async -> Result<
    Int, RemotePushClient.PushError
  > {
    @Shared(.remoteSettings) var settings
    let snapshot = settings
    guard snapshot.credentials.isComplete else {
      return .failure(.init(message: "Set the Team ID, Key ID and companion bundle ID in Settings → Remote Access."))
    }
    guard !snapshot.devices.isEmpty else {
      return .failure(.init(message: "No devices registered. Open Supacode Remote on your iPhone or iPad once."))
    }
    if !ignoringAwayRule, snapshot.onlyWhenAway, !Self.isAway(afterMinutes: snapshot.awayAfterMinutes) {
      return .success(0)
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
    let body: Data
    do {
      body = try APNsRequestBuilder.body(for: alert)
    } catch {
      return .failure(.init(message: "Could not encode the push payload."))
    }

    var delivered = 0
    var lastFailure: String?
    var deadTokens: [String] = []
    for device in snapshot.devices {
      var request = URLRequest(url: APNsRequestBuilder.url(environment: device.environment, deviceToken: device.token))
      request.httpMethod = "POST"
      request.httpBody = body
      for (field, value) in APNsRequestBuilder.headers(credentials: snapshot.credentials, jwt: jwt) {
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
      $settings.withLock { value in
        for token in deadTokens { value.removeDevice(token: token) }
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

  static func alert(
    for kind: RemotePushPayload.Kind,
    update: RemotePushClient.SurfaceUpdate
  ) -> APNsRequestBuilder.Alert {
    let agent = update.agentName ?? "Agent"
    let place = [update.repositoryName, update.worktreeName].compactMap { $0 }.joined(separator: " › ")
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
