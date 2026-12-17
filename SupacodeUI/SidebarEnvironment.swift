import SupacodeRemoteKit
import SwiftUI

/// Resolves a semantic text style to the font a platform wants. The Mac injects
/// its chrome-text-size font (`appFont`); iOS keeps the Dynamic Type default.
///
/// Equatable on `token` (closures can't be compared), so re-injecting an
/// unchanged resolver doesn't invalidate every row below it.
public struct SidebarFontResolver: Sendable, Equatable {
  public var token: String
  public var resolve: @MainActor @Sendable (Font.TextStyle, Font.Weight?, Bool) -> Font

  public init(token: String, resolve: @escaping @MainActor @Sendable (Font.TextStyle, Font.Weight?, Bool) -> Font) {
    self.token = token
    self.resolve = resolve
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.token == rhs.token }

  public static let system = SidebarFontResolver(token: "system") { style, weight, monospaced in
    var font = Font.system(style)
    if let weight { font = font.weight(weight) }
    if monospaced { font = font.monospaced() }
    return font
  }
}

/// Applies the busy shimmer to a row title. The Mac injects its Core Animation
/// shimmer (it keeps the sweep off the main thread); iOS uses `SidebarPulse`.
public struct SidebarShimmerStyle: Sendable, Equatable {
  public var token: String
  public var apply: @MainActor @Sendable (AnyView, Bool) -> AnyView

  public init(token: String, apply: @escaping @MainActor @Sendable (AnyView, Bool) -> AnyView) {
    self.token = token
    self.apply = apply
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.token == rhs.token }

  public static let pulse = SidebarShimmerStyle(token: "pulse") { view, isActive in
    AnyView(view.modifier(SidebarPulse(isActive: isActive)))
  }
}

extension EnvironmentValues {
  @Entry public var sidebarFont: SidebarFontResolver = .system
  @Entry public var sidebarShimmer: SidebarShimmerStyle = .pulse
}

extension View {
  /// `font(_:)` through the platform's `SidebarFontResolver`.
  public func sidebarFont(_ style: Font.TextStyle, weight: Font.Weight? = nil, monospaced: Bool = false)
    -> some View
  {
    modifier(SidebarFontModifier(style: style, weight: weight, monospaced: monospaced))
  }
}

private struct SidebarFontModifier: ViewModifier {
  @Environment(\.sidebarFont) private var resolver
  let style: Font.TextStyle
  let weight: Font.Weight?
  let monospaced: Bool

  func body(content: Content) -> some View {
    content.font(resolver.resolve(style, weight, monospaced))
  }
}

/// Gentle opacity pulse: the cross-platform stand-in for the Mac's shimmer.
/// Held still under Reduce Motion.
public struct SidebarPulse: ViewModifier {
  let isActive: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(isActive: Bool) {
    self.isActive = isActive
  }

  public func body(content: Content) -> some View {
    if isActive, !reduceMotion {
      content.phaseAnimator([false, true]) { view, dimmed in
        view.opacity(dimmed ? 0.55 : 1)
      } animation: { _ in
        .easeInOut(duration: 0.9)
      }
    } else {
      content
    }
  }
}
