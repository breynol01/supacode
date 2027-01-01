import SupacodeRemoteKit
import SwiftUI

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

extension SidebarRowPresentation.Tint {
  /// System palette for named tints; a user-picked hex is the only custom color.
  public var color: Color {
    switch self {
    case .red: .red
    case .orange: .orange
    case .yellow: .yellow
    case .green: .green
    case .teal: .teal
    case .blue: .blue
    case .purple: .purple
    case .custom(let hex): Self.color(fromHex: hex) ?? .gray
    }
  }

  static func color(fromHex hex: String) -> Color? {
    var raw = Substring(hex)
    if raw.hasPrefix("#") { raw = raw.dropFirst() }
    guard raw.count == 6 || raw.count == 8, let value = UInt64(raw, radix: 16) else { return nil }
    let hasAlpha = raw.count == 8
    let red = Double((value >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
    let green = Double((value >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
    let blue = Double((value >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
    let alpha = hasAlpha ? Double(value & 0xFF) / 255 : 1
    return Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
  }
}

extension SidebarRowPresentation.Accent {
  public func style(emphasized: Bool) -> AnyShapeStyle {
    guard !emphasized else { return AnyShapeStyle(.secondary) }
    return switch self {
    case .main: AnyShapeStyle(.yellow)
    case .pinned: AnyShapeStyle(.orange)
    case .default: AnyShapeStyle(.tertiary)
    }
  }
}

extension SidebarRowPresentation.PullRequestIcon {
  public var style: AnyShapeStyle {
    switch self {
    case .branch: AnyShapeStyle(.secondary)
    case .open: AnyShapeStyle(.green)
    case .draft: AnyShapeStyle(.tertiary)
    case .queued: AnyShapeStyle(.brown)
    case .merged: AnyShapeStyle(.purple)
    case .closed: AnyShapeStyle(.red)
    }
  }
}

extension SidebarRowPresentation.CheckState {
  public var symbolName: String {
    switch self {
    case .passing: "checkmark"
    case .failing: "xmark"
    case .inProgress: "ellipsis"
    }
  }

  public var color: Color {
    switch self {
    case .passing: .green
    case .failing: .red
    case .inProgress: .yellow
    }
  }
}

extension SidebarRowPresentation.ReviewState {
  public var color: Color {
    switch self {
    case .approved: .green
    case .changesRequested: .red
    case .reviewRequired: .orange
    }
  }
}

extension SidebarRowPresentation.ContextUsage.Level {
  public var style: AnyShapeStyle {
    switch self {
    case .normal: AnyShapeStyle(.secondary)
    case .elevated: AnyShapeStyle(.orange)
    case .critical: AnyShapeStyle(.red)
    }
  }
}

/// Image assets the shared components draw (agent marks, git glyphs). They
/// live in each host app's asset catalog under the same names.
public enum SidebarAssets {
  public static func exists(_ name: String) -> Bool {
    #if canImport(UIKit)
      UIImage(named: name) != nil
    #elseif canImport(AppKit)
      NSImage(named: name) != nil
    #else
      false
    #endif
  }

  /// Every asset name the shared sidebar can ask for, for host-catalog tests.
  public static let gitGlyphNames: [String] = [
    SidebarRowPresentation.PullRequestIcon.branch, .open, .draft, .queued, .merged, .closed,
  ].map(\.assetName)
}

extension ShapeStyle where Self == AnyShapeStyle {
  /// The row background a badge knocks its glyph out of.
  static var sidebarBackground: AnyShapeStyle {
    #if os(macOS)
      AnyShapeStyle(.windowBackground)
    #else
      AnyShapeStyle(.background)
    #endif
  }
}
