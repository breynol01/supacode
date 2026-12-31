import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#endif

/// Token-based (`.p8`) APNs request construction, free of networking so it can
/// be unit tested with a fixed key and clock.
public enum APNsRequestBuilder {
  public struct Credentials: Equatable, Sendable {
    /// 10-character Apple Developer Team ID (JWT `iss`).
    public var teamID: String
    /// 10-character key ID of the `.p8` auth key (JWT `kid`).
    public var keyID: String
    /// The companion app's bundle ID (`apns-topic`).
    public var topic: String

    public init(teamID: String, keyID: String, topic: String) {
      self.teamID = teamID
      self.keyID = keyID
      self.topic = topic
    }

    public var isComplete: Bool {
      [teamID, keyID, topic].allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
  }

  public struct Alert: Equatable, Sendable {
    public var title: String
    public var body: String
    public var payload: RemotePushPayload
    /// Groups notifications per worktree in Notification Center.
    public var threadID: String?

    public init(title: String, body: String, payload: RemotePushPayload, threadID: String?) {
      self.title = title
      self.body = body
      self.payload = payload
      self.threadID = threadID
    }
  }

  public enum BuildError: Error, Equatable {
    case invalidKey
    case encodingFailed
  }

  /// APNs rejects tokens older than an hour and throttles ones refreshed more
  /// often than every 20 minutes; 50 minutes sits safely between.
  public static let tokenLifetime: TimeInterval = 50 * 60

  public static func url(environment: RemotePushEnvironment, deviceToken: String) -> URL {
    // Token is validated hex, so it is URL-safe.
    URL(string: "https://\(environment.host)/3/device/\(deviceToken)")!
  }

  public static func headers(credentials: Credentials, jwt: String) -> [String: String] {
    [
      "authorization": "bearer \(jwt)",
      "apns-topic": credentials.topic,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "content-type": "application/json",
    ]
  }

  public static func body(for alert: Alert) throws -> Data {
    var aps: [String: Any] = [
      "alert": ["title": alert.title, "body": alert.body],
      "sound": "default",
      "interruption-level": alert.payload.kind == .awaitingInput ? "time-sensitive" : "active",
    ]
    if let threadID = alert.threadID { aps["thread-id"] = threadID }
    // Fork (actionable pushes): picks the companion's registered buttons.
    if let category = alert.payload.prompt.flatMap(RemotePushCategory.identifier(for:)) {
      aps["category"] = category
    }
    let payloadData = try JSONEncoder().encode(alert.payload)
    guard let payloadObject = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
      throw BuildError.encodingFailed
    }
    let root: [String: Any] = ["aps": aps, RemoteProtocol.pushPayloadKey: payloadObject]
    return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
  }

  /// Fork (remote widget): tells WidgetKit to reload the widget. It carries no
  /// data; the widget fetches its own.
  public static func widgetHeaders(credentials: Credentials, jwt: String) -> [String: String] {
    headers(credentials: credentials, jwt: jwt).merging([
      "apns-topic": "\(credentials.topic).push-type.widgets",
      "apns-push-type": "widgets",
    ]) { $1 }
  }

  public static let widgetBody = Data(#"{"aps":{"content-changed":true}}"#.utf8)

  static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// The unsigned `header.claims` part of the provider token.
  public static func signingInput(credentials: Credentials, issuedAt: Date) -> String {
    let header = #"{"alg":"ES256","kid":"\#(credentials.keyID)"}"#
    let claims = #"{"iss":"\#(credentials.teamID)","iat":\#(Int(issuedAt.timeIntervalSince1970))}"#
    return base64URL(Data(header.utf8)) + "." + base64URL(Data(claims.utf8))
  }

  #if canImport(CryptoKit)
    /// ES256 provider token. `pem` is the contents of the `.p8` file.
    public static func jwt(credentials: Credentials, pem: String, issuedAt: Date) throws -> String {
      let key: P256.Signing.PrivateKey  // gitleaks:allow (parses a key passed in at runtime; no key here)
      do {
        key = try P256.Signing.PrivateKey(pemRepresentation: pem)
      } catch {
        throw BuildError.invalidKey
      }
      let input = signingInput(credentials: credentials, issuedAt: issuedAt)
      // JWS ES256 wants the raw 64-byte r||s form, not DER.
      let signature = try key.signature(for: Data(input.utf8)).rawRepresentation
      return input + "." + base64URL(signature)
    }

    /// Validates a `.p8` before it is stored.
    public static func isValidKey(pem: String) -> Bool {
      (try? P256.Signing.PrivateKey(pemRepresentation: pem)) != nil
    }
  #endif

  /// APNs response reasons that mean the device token is dead and should be dropped.
  public static func isUnregistered(status: Int, reason: String?) -> Bool {
    status == 410 || (status == 400 && (reason == "BadDeviceToken" || reason == "DeviceTokenNotForTopic"))
  }
}
