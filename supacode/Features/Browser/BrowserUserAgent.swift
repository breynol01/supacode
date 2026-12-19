import Foundation

/// The application name appended to the `WKWebView` user agent. A bare
/// `WKWebView` user agent ends at `(KHTML, like Gecko)`, so user-agent sniffers
/// (Atlassian among them) reject it as an unsupported browser; with the
/// `Version/x Safari/605.1.15` tail the pane presents as Safari.
nonisolated enum BrowserUserAgent {
  static let fallbackApplicationName = "Version/26.0 Safari/605.1.15"

  static let applicationName = applicationName(safariVersion: installedSafariVersion)

  static var installedSafariVersion: String? {
    Bundle(path: "/Applications/Safari.app")?
      .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  }

  static func applicationName(safariVersion: String?) -> String {
    guard
      let first = safariVersion?.split(separator: ".", omittingEmptySubsequences: false).first,
      let major = Int(first), major > 0
    else { return fallbackApplicationName }
    return "Version/\(major).0 Safari/605.1.15"
  }
}
