import AppKit
import ComposableArchitecture
import SupacodeRemoteKit
import SupacodeUI

/// Fork (email drafts): opens a Claude panel draft in Google Chrome, in the
/// profile signed in to the draft's Gmail account, so Gmail opens on the
/// right inbox. A choice from the row's "Open In" menu (another profile, or
/// the default browser) is remembered per account and wins over the match.
///
/// The profile list duplicates `ChromeCookieStore.profiles` on
/// fork/browser-pane, which is not in this stack; fold them together if the
/// two branches ever share an ancestor.
nonisolated enum EmailDraftMacOpener {
  /// A Chrome profile: its folder ("Default", "Profile 1"), the name Chrome
  /// shows, and the Google account signed in to it.
  struct Profile: Equatable, Sendable {
    let directory: String
    let name: String
    let account: String?
  }

  static let chromeBundleIdentifier = "com.google.Chrome"
  static let defaultBrowserID = "default-browser"
  static let localStateURL = URL.homeDirectory
    .appending(path: "Library/Application Support/Google/Chrome/Local State")

  static func storageKey(account: String?) -> String {
    "emailDraftOpenIn.\((account ?? "").lowercased())"
  }

  /// Chrome's profiles from its Local State file, sorted by name; empty when unreadable.
  static func profiles(localState: Data?) -> [Profile] {
    guard let localState,
      let json = try? JSONSerialization.jsonObject(with: localState) as? [String: Any],
      let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any]
    else { return [] }
    return cache.map { directory, value in
      let info = value as? [String: Any]
      let name = (info?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? directory
      let account = (info?["user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      return Profile(directory: directory, name: name, account: account)
    }
    .sorted { lhs, rhs in
      let order = lhs.name.localizedStandardCompare(rhs.name)
      return order == .orderedSame ? lhs.directory < rhs.directory : order == .orderedAscending
    }
  }

  static func target(_ profile: Profile) -> EmailDraftOpener.Target {
    .init(id: profile.directory, title: "Chrome (\(profile.name))", systemImage: "globe")
  }

  static let defaultBrowserTarget = EmailDraftOpener.Target(
    id: defaultBrowserID, title: "Default Browser", systemImage: "safari")

  /// Every Chrome profile, then the default browser.
  static func targets(profiles: [Profile]) -> [EmailDraftOpener.Target] {
    profiles.map(target) + [defaultBrowserTarget]
  }

  /// Where a tap goes: the remembered choice, else the profile signed in to
  /// the account, else the default browser when there is no Chrome to pick
  /// from; nil means ask.
  static func resolve(
    account: String?, remembered: String, profiles: [Profile]
  ) -> EmailDraftOpener.Target? {
    if remembered == defaultBrowserID { return defaultBrowserTarget }
    if let picked = profiles.first(where: { $0.directory == remembered }) { return target(picked) }
    if let account, let match = profiles.first(where: { $0.account?.caseInsensitiveCompare(account) == .orderedSame }) {
      return target(match)
    }
    return profiles.isEmpty ? defaultBrowserTarget : nil
  }

  /// Arguments that open `url` in a profile of a running or new Chrome.
  static func chromeArguments(url: URL, profile: String) -> [String] {
    ["--profile-directory=\(profile)", url.absoluteString]
  }

  @MainActor
  static func installedProfiles() -> [Profile] {
    guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeBundleIdentifier) != nil
    else { return [] }
    return profiles(localState: try? Data(contentsOf: localStateURL))
  }

  @MainActor
  static func remembered(account: String?) -> String {
    @Shared(.appStorage(storageKey(account: account))) var choice = ""
    return choice
  }

  @MainActor
  static func remember(_ id: String, account: String?) {
    @Shared(.appStorage(storageKey(account: account))) var choice = ""
    $choice.withLock { $0 = id }
  }

  @MainActor
  static func open(_ url: URL, target: EmailDraftOpener.Target) {
    guard target.id != defaultBrowserID,
      let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeBundleIdentifier)
    else {
      NSWorkspace.shared.open(url)
      return
    }
    // A new instance hands its arguments to the running Chrome, which opens
    // the URL in that profile's window (the browser pane's sign-in does the same).
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.activates = true
    configuration.arguments = chromeArguments(url: url, profile: target.id)
    NSWorkspace.shared.openApplication(at: chrome, configuration: configuration) { _, error in
      guard error != nil else { return }
      Task { @MainActor in NSWorkspace.shared.open(url) }
    }
  }

  @MainActor
  static var opener: EmailDraftOpener {
    EmailDraftOpener(
      resolved: { draft in
        resolve(account: draft.account, remembered: remembered(account: draft.account), profiles: installedProfiles())
      },
      targets: { _ in targets(profiles: installedProfiles()) },
      open: { draft, target, remember in
        if remember { Self.remember(target.id, account: draft.account) }
        guard let url = draft.link else { return }
        open(url, target: target)
      }
    )
  }
}
