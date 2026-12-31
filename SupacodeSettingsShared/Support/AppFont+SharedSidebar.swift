import SwiftUI

// Fork (shared sidebar): lets the app hand `appFont`'s resolution to the
// cross-platform sidebar components, which can't import this macOS module.
extension EnvironmentValues {
  /// The chrome text size `appFont` scales by.
  public var appChromeTextSizeValue: ChromeTextSize { uiChromeTextSize }
}

public enum AppFontResolution {
  /// The exact font `appFont(style, weight:, monospaced:)` applies at `size`.
  public static func font(
    _ style: Font.TextStyle, size: ChromeTextSize, weight: Font.Weight?, monospaced: Bool
  ) -> Font {
    AppFontMetrics.resolvedFont(for: style, size: size, weight: weight, monospaced: monospaced)
  }
}
