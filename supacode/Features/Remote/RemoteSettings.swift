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
  /// Fork (actionable pushes): an awaiting-input push carries the agent's
  /// question or plan, with buttons to answer it from the phone or the watch.
  var actionablePush = true
  var pushOnAwaitingInput = true
  var pushOnFinished = true
  var pushOnError = true
  /// Mirror the Mac's terminal notifications (OSC 9/777, agent hooks).
  var pushOnTerminalNotifications = true
  var devices: [RemoteDevice] = []
  /// Fork (remote widget): widget push tokens, apart from `devices` so they
  /// never get an alert or take one of its slots.
  var widgetDevices: [RemoteDevice] = []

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
    actionablePush = try container.decodeIfPresent(Bool.self, forKey: .actionablePush) ?? defaults.actionablePush
    pushOnAwaitingInput =
      try container.decodeIfPresent(Bool.self, forKey: .pushOnAwaitingInput) ?? defaults.pushOnAwaitingInput
    pushOnFinished = try container.decodeIfPresent(Bool.self, forKey: .pushOnFinished) ?? defaults.pushOnFinished
    pushOnError = try container.decodeIfPresent(Bool.self, forKey: .pushOnError) ?? defaults.pushOnError
    pushOnTerminalNotifications =
      try container.decodeIfPresent(Bool.self, forKey: .pushOnTerminalNotifications)
      ?? defaults.pushOnTerminalNotifications
    devices = (try? container.decodeIfPresent([RemoteDevice].self, forKey: .devices)) ?? []
    widgetDevices = (try? container.decodeIfPresent([RemoteDevice].self, forKey: .widgetDevices)) ?? []
  }

  var credentials: APNsRequestBuilder.Credentials {
    APNsRequestBuilder.Credentials(teamID: teamID, keyID: keyID, topic: topic)
  }

  /// Insert or refresh a device by token, newest first, capped.
  mutating func register(_ device: RemoteDevice, for target: RemotePushTarget = .alert) {
    let list = Self.list(for: target)
    self[keyPath: list].removeAll { $0.token == device.token }
    self[keyPath: list].insert(device, at: 0)
    self[keyPath: list] = Array(self[keyPath: list].prefix(Self.maxDevices))
  }

  mutating func removeDevice(token: String, for target: RemotePushTarget = .alert) {
    self[keyPath: Self.list(for: target)].removeAll { $0.token == token }
  }

  static func list(for target: RemotePushTarget) -> WritableKeyPath<RemoteSettings, [RemoteDevice]> {
    switch target {
    case .alert: \.devices
    case .widget: \.widgetDevices
    }
  }

  /// Reading a tab's prompt runs the CLI, so only when a push could carry it.
  var wantsPromptContent: Bool {
    pushEnabled && actionablePush && !devices.isEmpty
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
