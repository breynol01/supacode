import CryptoKit
import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (remote companion): pure logic behind the iOS companion's Mac side.
struct RemoteCompanionTests {
  // MARK: Push transitions.

  @Test func transitionsFireOnAttentionAndOnFinishingWork() {
    #expect(RemotePushTracker.kind(from: nil, to: .awaitingInput) == .awaitingInput)
    #expect(RemotePushTracker.kind(from: .busy, to: .awaitingInput) == .awaitingInput)
    #expect(RemotePushTracker.kind(from: .busy, to: .error) == .error)
    #expect(RemotePushTracker.kind(from: .busy, to: .idle) == .finished)
    #expect(RemotePushTracker.kind(from: .compacting, to: nil) == .finished)
  }

  @Test func transitionsIgnoreRepeatsAndAcknowledgement() {
    #expect(RemotePushTracker.kind(from: .awaitingInput, to: .awaitingInput) == nil)
    #expect(RemotePushTracker.kind(from: .error, to: .error) == nil)
    // Focusing a blocked surface idles it; that is not "finished".
    #expect(RemotePushTracker.kind(from: .awaitingInput, to: .idle) == nil)
    #expect(RemotePushTracker.kind(from: nil, to: .busy) == nil)
    #expect(RemotePushTracker.kind(from: .idle, to: nil) == nil)
  }

  @Test func trackerRemembersPerSurfaceState() {
    var tracker = RemotePushTracker()
    let surface = UUID()
    let first = tracker.transition(surfaceID: surface, current: .busy)
    let repeated = tracker.transition(surfaceID: surface, current: .busy)
    let finished = tracker.transition(surfaceID: surface, current: .idle)
    let gone = tracker.transition(surfaceID: surface, current: nil)
    #expect(first == nil)
    #expect(repeated == nil)
    #expect(finished == .finished)
    #expect(gone == nil)
    #expect(tracker.lastActivity[surface] == nil)
  }

  @Test func sendSlotDedupesWithinTheWindowPerSurface() {
    var tracker = RemotePushTracker()
    let surface = UUID()
    let other = UUID()
    let start = Date(timeIntervalSince1970: 1_000)
    let firstSend = tracker.claimSend(surfaceID: surface, kind: .awaitingInput, now: start)
    let tooSoon = tracker.claimSend(surfaceID: surface, kind: .awaitingInput, now: start.addingTimeInterval(5))
    let otherSurface = tracker.claimSend(surfaceID: other, kind: .awaitingInput, now: start.addingTimeInterval(5))
    let afterWindow = tracker.claimSend(
      surfaceID: surface, kind: .awaitingInput, now: start.addingTimeInterval(RemotePushTracker.dedupeWindow))
    #expect(firstSend)
    #expect(!tooSoon)
    #expect(otherSurface)
    #expect(afterWindow)
  }

  @Test func promptAndItsTerminalNotificationAreOnePush() {
    var tracker = RemotePushTracker()
    let surface = UUID()
    let start = Date(timeIntervalSince1970: 1_000)
    let agentPush = tracker.claimSend(surfaceID: surface, kind: .awaitingInput, now: start)
    let forwarded = tracker.claimSend(surfaceID: surface, kind: .notification, now: start.addingTimeInterval(1))
    #expect(agentPush)
    #expect(!forwarded)
  }

  @Test func finishedIsNotSwallowedByTheQuicklyAnsweredPrompt() {
    var tracker = RemotePushTracker()
    let surface = UUID()
    let start = Date(timeIntervalSince1970: 1_000)
    let prompt = tracker.claimSend(surfaceID: surface, kind: .awaitingInput, now: start)
    let finished = tracker.claimSend(surfaceID: surface, kind: .finished, now: start.addingTimeInterval(8))
    let finishedAgain = tracker.claimSend(surfaceID: surface, kind: .finished, now: start.addingTimeInterval(9))
    #expect(prompt)
    #expect(finished)
    #expect(!finishedAgain)
  }

  @Test func surfacesWithAnAgentAreKnownUntilTheAgentGoes() {
    var tracker = RemotePushTracker()
    let surface = UUID()
    #expect(!tracker.hasAgent(surfaceID: surface))
    _ = tracker.transition(surfaceID: surface, current: .awaitingInput)
    #expect(tracker.hasAgent(surfaceID: surface))
    _ = tracker.transition(surfaceID: surface, current: nil)
    #expect(!tracker.hasAgent(surfaceID: surface))
  }

  @Test func forgetClearsEverySendSlotForTheSurface() {
    var tracker = RemotePushTracker()
    let surface = UUID()
    let start = Date(timeIntervalSince1970: 1_000)
    _ = tracker.claimSend(surfaceID: surface, kind: .awaitingInput, now: start)
    _ = tracker.claimSend(surfaceID: surface, kind: .finished, now: start)
    tracker.forget(surfaceID: surface)
    let prompt = tracker.claimSend(surfaceID: surface, kind: .awaitingInput, now: start.addingTimeInterval(1))
    let finished = tracker.claimSend(surfaceID: surface, kind: .finished, now: start.addingTimeInterval(1))
    #expect(prompt)
    #expect(finished)
  }

  @Test func headlinePicksTheMostUrgentActivity() {
    #expect(RemotePushTracker.headline([.idle, .busy, .awaitingInput]) == .awaitingInput)
    #expect(RemotePushTracker.headline([.idle, .error, .busy]) == .error)
    #expect(RemotePushTracker.headline([]) == nil)
  }

  // MARK: Settings.

  @Test func registeringDedupesByTokenNewestFirstAndCaps() {
    var settings = RemoteSettings()
    let date = Date(timeIntervalSince1970: 0)
    for index in 0..<(RemoteSettings.maxDevices + 2) {
      settings.register(
        RemoteDevice(token: "aa\(index)", environment: .production, name: "\(index)", registeredAt: date))
    }
    #expect(settings.devices.count == RemoteSettings.maxDevices)
    settings.register(RemoteDevice(token: "aa5", environment: .sandbox, name: "again", registeredAt: date))
    #expect(settings.devices.first?.name == "again")
    #expect(settings.devices.filter { $0.token == "aa5" }.count == 1)
  }

  @Test func settingsDecodeMissingFieldsAsDefaults() throws {
    let decoded = try JSONDecoder().decode(RemoteSettings.self, from: Data(#"{"pushEnabled":true}"#.utf8))
    #expect(decoded.pushEnabled)
    #expect(decoded.onlyWhenAway)
    #expect(decoded.devices.isEmpty)
  }

  // MARK: APNs.

  @Test func providerTokenVerifiesWithTheKeysPublicHalf() throws {
    let key = P256.Signing.PrivateKey()
    let credentials = APNsRequestBuilder.Credentials(teamID: "TEAM123456", keyID: "KEY1234567", topic: "app.example")
    let issuedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let jwt = try APNsRequestBuilder.jwt(credentials: credentials, pem: key.pemRepresentation, issuedAt: issuedAt)
    let parts = jwt.split(separator: ".").map(String.init)
    #expect(parts.count == 3)
    #expect(parts[0] + "." + parts[1] == APNsRequestBuilder.signingInput(credentials: credentials, issuedAt: issuedAt))
    let header = try #require(Self.decodeBase64URL(parts[0]))
    #expect(String(bytes: header, encoding: .utf8) == #"{"alg":"ES256","kid":"KEY1234567"}"#)
    let claims = try #require(Self.decodeBase64URL(parts[1]))
    #expect(String(bytes: claims, encoding: .utf8) == #"{"iss":"TEAM123456","iat":1700000000}"#)
    let signature = try P256.Signing.ECDSASignature(rawRepresentation: try #require(Self.decodeBase64URL(parts[2])))
    #expect(key.publicKey.isValidSignature(signature, for: Data((parts[0] + "." + parts[1]).utf8)))
  }

  @Test func invalidKeyIsRejected() {
    #expect(!APNsRequestBuilder.isValidKey(pem: "not a key"))
    #expect(APNsRequestBuilder.isValidKey(pem: P256.Signing.PrivateKey().pemRepresentation))
  }

  @Test func bodyCarriesAlertAndCompanionPayload() throws {
    let alert = APNsRequestBuilder.Alert(
      title: "repo › feature",
      body: "Claude Code is waiting for you.",
      payload: RemotePushPayload(kind: .awaitingInput, worktreeID: "%2Frepo", surfaceID: "S"),
      threadID: "%2Frepo"
    )
    let object = try #require(
      try JSONSerialization.jsonObject(with: APNsRequestBuilder.body(for: alert)) as? [String: Any])
    let aps = try #require(object["aps"] as? [String: Any])
    #expect(aps["thread-id"] as? String == "%2Frepo")
    #expect(aps["interruption-level"] as? String == "time-sensitive")
    let custom = try #require(object[RemoteProtocol.pushPayloadKey] as? [String: Any])
    #expect(custom["kind"] as? String == "awaitingInput")
    #expect(custom["surfaceID"] as? String == "S")
  }

  @Test func deadTokensAreRecognized() {
    #expect(APNsRequestBuilder.isUnregistered(status: 410, reason: "Unregistered"))
    #expect(APNsRequestBuilder.isUnregistered(status: 400, reason: "BadDeviceToken"))
    #expect(!APNsRequestBuilder.isUnregistered(status: 403, reason: "ExpiredProviderToken"))
  }

  // MARK: Companion command lines.

  @Test func commandLinesQuoteEveryArgument() {
    let builder = RemoteCommandBuilder(cliPath: "/Apps/Supa code.app/bin/supacode")
    #expect(
      builder.sendText(worktreeID: "%2Frepo", tabID: "T", text: "echo 'hi'; rm -rf /")
        == #"'/Apps/Supa code.app/bin/supacode' 'tab' 'send' '-w' '%2Frepo' '-t' 'T' "#
        + #"'-i' 'echo '\''hi'\''; rm -rf /' '--background'"#
    )
    #expect(builder.attach(surfaceID: "S").hasPrefix("exec '/Apps/Supa code.app/bin/supacode' 'remote' 'attach'"))
  }

  @Test func newWorktreeOmitsBlankOptionalArguments() {
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    let line = builder.newWorktree(.init(repositoryID: "%2Frepo", branch: "  ", base: nil, fetch: true, pin: false))
    #expect(line == "'supacode' 'repo' 'worktree-new' '-r' '%2Frepo' '--fetch' '--background'")
  }

  private static func decodeBase64URL(_ value: String) -> Data? {
    var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while base64.count % 4 != 0 { base64 += "=" }
    return Data(base64Encoded: base64)
  }
}
