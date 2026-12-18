import Foundation
import Sharing
import SupacodeRemoteKit
import SupacodeSettingsShared

/// Fork (remote companion) settings, kept in their own file
/// (`~/.config/supacode/remote.json`) instead of `GlobalSettings` so the fork
/// never touches upstream's settings schema. The APNs `.p8` key is **not** here:
/// it lives in the macOS Keychain (`RemotePushKeychain`).
nonisolated struct RemoteSettings: Codable, Equatable, Sendable {
  var pushEnabled = false
  /// Apple Developer Team ID (JWT `iss`).
  var teamID = ""
  /// Key ID of the `.p8` APNs auth key (JWT `kid`).
  var keyID = ""
  /// The companion's bundle ID, sent as `apns-topic`.
  var topic = ""
  /// Push only when the Mac looks unattended (no input for `awayAfterMinutes`
  /// or the screen is locked), so a desk session doesn't buzz the phone too.
  var onlyWhenAway = true
  var awayAfterMinutes = 2
  var pushOnAwaitingInput = true
  var pushOnFinished = true
  var pushOnError = true
  /// Mirror the Mac's terminal notifications (OSC 9/777, agent hooks).
  var pushOnTerminalNotifications = true
  var devices: [RemoteDevice] = []

  static let maxDevices = 10

  init() {}

  init(from decoder: any Decoder) throws {
    // Every field optional on decode so adding one never resets the file.
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = RemoteSettings()
    pushEnabled = try container.decodeIfPresent(Bool.self, forKey: .pushEnabled) ?? defaults.pushEnabled
    teamID = try container.decodeIfPresent(String.self, forKey: .teamID) ?? defaults.teamID
    keyID = try container.decodeIfPresent(String.self, forKey: .keyID) ?? defaults.keyID
    topic = try container.decodeIfPresent(String.self, forKey: .topic) ?? defaults.topic
    onlyWhenAway = try container.decodeIfPresent(Bool.self, forKey: .onlyWhenAway) ?? defaults.onlyWhenAway
    awayAfterMinutes =
      try container.decodeIfPresent(Int.self, forKey: .awayAfterMinutes) ?? defaults.awayAfterMinutes
    pushOnAwaitingInput =
      try container.decodeIfPresent(Bool.self, forKey: .pushOnAwaitingInput) ?? defaults.pushOnAwaitingInput
    pushOnFinished = try container.decodeIfPresent(Bool.self, forKey: .pushOnFinished) ?? defaults.pushOnFinished
    pushOnError = try container.decodeIfPresent(Bool.self, forKey: .pushOnError) ?? defaults.pushOnError
    pushOnTerminalNotifications =
      try container.decodeIfPresent(Bool.self, forKey: .pushOnTerminalNotifications)
      ?? defaults.pushOnTerminalNotifications
    devices = (try? container.decodeIfPresent([RemoteDevice].self, forKey: .devices)) ?? []
  }

  var credentials: APNsRequestBuilder.Credentials {
    APNsRequestBuilder.Credentials(teamID: teamID, keyID: keyID, topic: topic)
  }

  /// Insert or refresh a device by token, newest first, capped.
  mutating func register(_ device: RemoteDevice) {
    devices.removeAll { $0.token == device.token }
    devices.insert(device, at: 0)
    if devices.count > Self.maxDevices {
      devices.removeLast(devices.count - Self.maxDevices)
    }
  }

  mutating func removeDevice(token: String) {
    devices.removeAll { $0.token == token }
  }

  func wantsPush(for kind: RemotePushPayload.Kind) -> Bool {
    switch kind {
    case .awaitingInput: pushOnAwaitingInput
    case .finished: pushOnFinished
    case .error: pushOnError
    case .notification: pushOnTerminalNotifications
    case .test: true
    }
  }
}

nonisolated extension SharedKey where Self == FileStorageKey<RemoteSettings>.Default {
  static var remoteSettings: Self {
    Self[
      .fileStorage(SupacodePaths.configBaseDirectory.appending(path: "remote.json", directoryHint: .notDirectory)),
      default: RemoteSettings()
    ]
  }
}
