import SupacodeRemoteKit
import SupacodeSettingsShared
import SupacodeUI
import SwiftUI

// Fork (shared sidebar): Mac styling for the shared `SupacodeUI` row components.
extension View {
  /// Routes the shared components' text through `appFont` (chrome text size)
  /// and their busy title through the Core Animation shimmer.
  func macSidebarRowEnvironment() -> some View {
    modifier(MacSidebarRowEnvironment())
  }
}

private struct MacSidebarRowEnvironment: ViewModifier {
  @Environment(\.appChromeTextSizeValue) private var textSize

  func body(content: Content) -> some View {
    let size = textSize
    content
      .environment(
        \.sidebarFont,
        SidebarFontResolver(token: "app-\(size.rawValue)") { style, weight, monospaced in
          AppFontResolution.font(style, size: size, weight: weight, monospaced: monospaced)
        }
      )
      .environment(\.sidebarShimmer, Self.shimmer)
  }

  private static let shimmer = SidebarShimmerStyle(token: "core-animation") { view, isActive in
    AnyView(view.shimmer(isActive: isActive))
  }
}

/// The shared trailing badges plus the Mac-only pieces: the unread dot opens
/// the notification popover, and holding ⌘ cross-fades in the hotkey hint.
struct MacSidebarRowTrailing: View {
  let row: SidebarRowPresentation
  let notifications: [WorktreeTerminalNotification]
  let shortcutHint: String?

  var body: some View {
    let hasHint = shortcutHint != nil
    // Cross-fade via opacity so flipping ⌘ doesn't snap the row.
    ZStack(alignment: .trailing) {
      SidebarRowTrailing(row: row) { dot in
        NotificationPopoverButton(notifications: notifications) { dot }
      }
      .opacity(hasHint ? 0 : 1)
      .allowsHitTesting(!hasHint)

      Text(shortcutHint ?? "")
        .appFont(.caption)
        .foregroundStyle(.secondary)
        .opacity(hasHint ? 1 : 0)
    }
    .animation(.easeInOut(duration: 0.15), value: hasHint)
  }
}
