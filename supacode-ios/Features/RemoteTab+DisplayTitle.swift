import Foundation
import SupacodeRemoteKit

/// Fork (remote pager): a phone-sized name for a tab. A tab started with a
/// command (`supacode pane split -i …`) is titled with the whole command line,
/// home paths and all; on a phone that reads as noise.
extension RemoteTab {
  var displayTitle: String { Self.displayTitle(title: title, view: view) }

  static let interpreters: Set<String> = [
    "node", "bun", "deno", "python", "python3", "ruby", "bash", "sh", "zsh", "npx",
  ]

  static func displayTitle(title: String, view: RemoteTabView?) -> String {
    if let view, view.isSupported { return "Side panel" }
    let trimmed = title.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return "Terminal" }
    let words = trimmed.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
    guard let first = words.first, first.contains("/") || interpreters.contains(first) else { return trimmed }
    // `node '/…/sidebar-watch.mjs' '/…/x.json'`: name it after the script.
    let program = interpreters.contains(Self.basename(first)) ? words.dropFirst().first ?? first : first
    let name = Self.basename(program)
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
    return String(name[..<dot])
  }

  private static func basename(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
  }
}
