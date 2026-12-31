import Foundation

/// Fork (remote widget): links into the companion app.
public enum RemoteDeepLink: Equatable, Sendable {
  /// A tab, or its worktree when `surfaceID` is nil.
  case open(worktreeID: String, surfaceID: String?)
  /// The session list.
  case list
  /// The share extension left something to pick up.
  case share
  /// Fork (remote voice): the voice screen.
  case voice

  public static let scheme = "supacode-remote"

  public init?(url: URL) {
    guard url.scheme?.lowercased() == Self.scheme else { return nil }
    switch url.host()?.lowercased() {
    case "share": self = .share
    case "list": self = .list
    case "voice": self = .voice
    case "open":
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      func value(_ name: String) -> String? {
        items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
      }
      guard let worktreeID = value("worktree") else { return nil }
      self = .open(worktreeID: worktreeID, surfaceID: value("surface"))
    default: return nil
    }
  }

  public var url: URL {
    var components = URLComponents()
    components.scheme = Self.scheme
    switch self {
    case .share: components.host = "share"
    case .list: components.host = "list"
    case .voice: components.host = "voice"
    case .open(let worktreeID, let surfaceID):
      components.host = "open"
      // Worktree IDs are already percent-encoded; this encodes their `%` too.
      components.queryItems =
        [URLQueryItem(name: "worktree", value: worktreeID)]
        + (surfaceID.map { [URLQueryItem(name: "surface", value: $0)] } ?? [])
    }
    return components.url ?? URL(string: "\(Self.scheme)://list")!
  }
}
