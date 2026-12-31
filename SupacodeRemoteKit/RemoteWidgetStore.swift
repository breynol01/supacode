import Foundation

/// Fork (remote widget): the App Group folder the app and its Home Screen
/// widget share. The app is the only writer of what lets the widget reach the
/// Mac (`host`, `pins`); both write the cached `summary`.
public struct RemoteWidgetStore: Sendable {
  public enum File: String, Sendable, CaseIterable {
    /// The app's `HostConfig`.
    case host = "host.json"
    /// Host keys the app has pinned, by `host:port`.
    case pins = "pins.json"
    /// The last summary either side fetched (`WidgetCache`).
    case summary = "summary.json"
    /// The widget push token the Mac last took (`WidgetPushRegistration`).
    case registration = "registration.json"
    /// Taps on the widget's ↻ (`WidgetRefreshTaps`).
    case taps = "taps.json"
    /// How the widget's last fetches went (time, memory), for diagnostics.
    case fetchLog = "fetch-log.json"
    /// Fork (remote voice): the projects Siri can name (`[RemoteProject]`).
    case projects = "projects.json"
    /// Fork (remote voice): a spoken prompt that hasn't reached the Mac (`VoiceDraft`).
    case voiceDraft = "voice-draft.json"
  }

  public var root: URL

  public init(root: URL) {
    self.root = root
  }

  /// The App Group ID from the bundle's Info.plist; also a keychain access group.
  public static func appGroupID(bundle: Bundle = .main) -> String? {
    guard let group = bundle.object(forInfoDictionaryKey: RemoteShareInbox.appGroupInfoKey) as? String, !group.isEmpty
    else { return nil }
    return group
  }

  /// Nil when the build has no App Group (a misconfigured signing).
  public static func appGroup(bundle: Bundle = .main) -> RemoteWidgetStore? {
    guard let group = appGroupID(bundle: bundle),
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { return nil }
    return RemoteWidgetStore(root: container.appending(path: "Widget", directoryHint: .isDirectory))
  }

  private func url(_ file: File) -> URL {
    root.appending(path: file.rawValue, directoryHint: .notDirectory)
  }

  public func read<Value: Decodable>(_ type: Value.Type, from file: File) -> Value? {
    guard let data = try? Data(contentsOf: url(file)) else { return nil }
    return try? RemoteCoding.decoder().decode(type, from: data)
  }

  /// Writes only when the contents changed; returns whether they did.
  @discardableResult
  public func write(_ value: some Encodable, to file: File) throws -> Bool {
    let data = try RemoteCoding.encoder().encode(value)
    if (try? Data(contentsOf: url(file))) == data { return false }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    // Readable while the phone is locked, so a refresh then still works.
    try data.write(to: url(file), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    return true
  }

  public func remove(_ file: File) {
    try? FileManager.default.removeItem(at: url(file))
  }
}
