import SupacodeRemoteKit
import SwiftUI

/// One sidebar row drawn from its presentation: leading icon, title and
/// subtitle, trailing badges. The Mac places the three parts inside its own
/// `Label`; iOS uses this composed form. Interaction (hover, swipes, popovers,
/// the ⌘ hint) stays with each platform's shell.
public struct SidebarRowContent<UnreadWrapper: View>: View {
  let row: SidebarRowPresentation
  let wrapUnread: (SidebarUnreadDot) -> UnreadWrapper

  public init(row: SidebarRowPresentation, wrapUnread: @escaping (SidebarUnreadDot) -> UnreadWrapper) {
    self.row = row
    self.wrapUnread = wrapUnread
  }

  public var body: some View {
    HStack(spacing: 8) {
      SidebarRowLeading(row: row)
      SidebarRowTitle(row: row)
      Spacer(minLength: 0)
      SidebarRowTrailing(row: row, wrapUnread: wrapUnread)
    }
  }
}

extension SidebarRowContent where UnreadWrapper == SidebarUnreadDot {
  public init(row: SidebarRowPresentation) {
    self.init(row: row) { $0 }
  }
}

// MARK: - Title.

/// Title (tinted, shimmering while busy) over the accent-colored subtitle.
public struct SidebarRowTitle: View, Equatable {
  let title: String
  let subtitle: SidebarRowPresentation.Subtitle
  let accent: SidebarRowPresentation.Accent
  let tint: SidebarRowPresentation.Tint?
  let role: String?
  let isBusy: Bool
  // `==` ignores @Environment; SwiftUI tracks env changes separately.
  @Environment(\.backgroundProminence) private var backgroundProminence
  @Environment(\.sidebarShimmer) private var shimmer

  public init(row: SidebarRowPresentation) {
    self.title = row.title
    self.subtitle = row.subtitle
    self.accent = row.accent
    self.tint = row.tint
    self.role = row.role
    self.isBusy = row.isBusy
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.accent == rhs.accent
      && lhs.tint == rhs.tint && lhs.role == rhs.role && lhs.isBusy == rhs.isBusy
  }

  public var body: some View {
    let isEmphasized = backgroundProminence == .increased
    let accentStyle = accent.style(emphasized: isEmphasized)
    VStack(alignment: .leading, spacing: 0) {
      let titleText = Text(title).sidebarFont(.body).lineLimit(1)
      HStack(spacing: 4) {
        if let tint, !isEmphasized {
          shimmer.apply(AnyView(titleText.foregroundStyle(tint.color)), isBusy)
        } else {
          shimmer.apply(AnyView(titleText), isBusy)
        }
        if let role {
          Text(role)
            .sidebarFont(.footnote)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .background(.quaternary, in: .capsule)
            .help("Role: \(role)")
            .accessibilityLabel("Role \(role)")
        }
      }
      switch subtitle {
      case .none:
        EmptyView()
      case .plain(let text):
        Text(text)
          .sidebarFont(.footnote)
          .foregroundStyle(accentStyle)
          .lineLimit(1)
      case .highlight(let repo, let repoTint, let trail, let hostLabel):
        let repoStyle: AnyShapeStyle =
          isEmphasized
          ? AnyShapeStyle(.secondary) : repoTint.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.secondary)
        // The repo and host keep their room; the trail yields first when narrow.
        HStack(spacing: 0) {
          Text(repo)
            .foregroundStyle(repoStyle)
            .lineLimit(1)
            .layoutPriority(1)
          if let hostLabel {
            Image(systemName: "wifi")
              .imageScale(.small)
              .foregroundStyle(.secondary)
              .help(hostLabel)
              .accessibilityLabel("Remote host \(hostLabel)")
              .padding(.leading, 3)
              .layoutPriority(1)
          }
          if let trail {
            Text(" · ").foregroundStyle(.secondary).lineLimit(1)
            Text(trail).foregroundStyle(accentStyle).lineLimit(1)
          }
        }
        .sidebarFont(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(trail.map { "\(repo), \($0)" } ?? repo)
      }
    }
  }
}

// MARK: - Leading icon.

/// Git glyph tinted by pull request state with a checks badge, or a system
/// symbol for folders, missing directories and lifecycle steps.
public struct SidebarRowLeading: View, Equatable {
  let isFolder: Bool
  let isMissing: Bool
  let lifecycle: SidebarRowPresentation.Lifecycle
  let icon: SidebarRowPresentation.PullRequestIcon
  let checks: SidebarRowPresentation.CheckState?
  let review: SidebarRowPresentation.ReviewState?
  let size: CGFloat
  // `==` ignores @Environment; SwiftUI tracks env changes separately.
  @Environment(\.backgroundProminence) private var backgroundProminence

  public init(row: SidebarRowPresentation, size: CGFloat = 16) {
    self.isFolder = row.isFolder
    self.isMissing = row.isMissing
    self.lifecycle = row.lifecycle
    self.icon = row.pullRequestIcon
    self.checks = row.checks
    self.review = row.pullRequest?.review
    self.size = size
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.isFolder == rhs.isFolder && lhs.isMissing == rhs.isMissing && lhs.lifecycle == rhs.lifecycle
      && lhs.icon == rhs.icon && lhs.checks == rhs.checks && lhs.review == rhs.review && lhs.size == rhs.size
  }

  private var isEmphasized: Bool { backgroundProminence == .increased }
  private var isSystemImage: Bool { lifecycle != .idle || isFolder || isMissing }

  private var systemIconName: String {
    if isMissing { return "exclamationmark.triangle.fill" }
    switch lifecycle {
    case .pending: return "truck.box.badge.clock"
    case .archiving: return "archivebox"
    case .deleting: return "trash"
    case .idle: return "folder"
    }
  }

  private var systemIconStyle: AnyShapeStyle {
    guard !isEmphasized else { return AnyShapeStyle(.secondary) }
    if isMissing { return AnyShapeStyle(.orange) }
    switch lifecycle {
    case .pending: return AnyShapeStyle(.blue)
    case .archiving: return AnyShapeStyle(.orange)
    case .deleting: return AnyShapeStyle(.red)
    case .idle: return AnyShapeStyle(.secondary)
    }
  }

  private var accessibilityText: String? {
    if isMissing { return "Working directory missing" }
    switch lifecycle {
    case .pending: return "Creating"
    case .archiving: return "Archiving"
    case .deleting: return "Deleting"
    case .idle: return nil
    }
  }

  private var helpText: String {
    if isSystemImage { return accessibilityText ?? "" }
    return [icon.statusDescription, review?.label, checks?.statusDescription].compactMap(\.self)
      .joined(separator: " · ")
  }

  public var body: some View {
    Group {
      if isSystemImage || !SidebarAssets.exists(icon.assetName) {
        Image(systemName: isSystemImage ? systemIconName : "arrow.triangle.branch")
          .resizable()
          .aspectRatio(contentMode: .fit)
          .fontWeight(.semibold)
          .foregroundStyle(isSystemImage ? systemIconStyle : icon.style)
          .opacity(isEmphasized ? 1 : 0.6)
      } else {
        Image(icon.assetName)
          .renderingMode(.template)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .foregroundStyle(isEmphasized ? AnyShapeStyle(.secondary) : icon.style)
          .opacity(isEmphasized ? 1 : 0.6)
      }
    }
    .frame(width: size, height: size)
    .overlay(alignment: .bottomTrailing) {
      if let checks, !isSystemImage {
        let badgeColor = AnyShapeStyle(checks.color)
        let background = AnyShapeStyle.sidebarBackground
        Image(systemName: checks.symbolName)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .symbolVariant(.circle.fill)
          .symbolRenderingMode(.palette)
          .fontWeight(.black)
          .frame(width: size * 0.625, height: size * 0.625)
          .foregroundStyle(isEmphasized ? badgeColor : background, isEmphasized ? background : badgeColor)
          .background(in: Circle())
          .accessibilityLabel(checks.statusDescription)
          .offset(x: 2, y: 2)
      }
    }
    .help(helpText)
    .accessibilityLabel(accessibilityText ?? "")
    .accessibilityHidden(accessibilityText == nil)
  }
}

// MARK: - Trailing badges.

/// Host, hibernation, diff, PR, context, agents, background work, then the
/// script/unread status dot, in that order on both platforms.
public struct SidebarRowTrailing<UnreadWrapper: View>: View {
  let row: SidebarRowPresentation
  let wrapUnread: (SidebarUnreadDot) -> UnreadWrapper

  public init(row: SidebarRowPresentation, wrapUnread: @escaping (SidebarUnreadDot) -> UnreadWrapper) {
    self.row = row
    self.wrapUnread = wrapUnread
  }

  public var body: some View {
    HStack(spacing: 6) {
      if row.isFolder, let hostLabel = row.hostLabel {
        Image(systemName: "wifi")
          .imageScale(.small)
          .sidebarFont(.subheadline)
          .foregroundStyle(.secondary)
          .help(hostLabel)
          .accessibilityLabel("Remote host \(hostLabel)")
      }
      if row.isDormant {
        SidebarDormantIndicator()
      }
      if let diff = row.diff, diff.added + diff.removed > 0 {
        SidebarDiffStatsBadge(diff: diff).equatable()
      }
      if let pullRequest = row.pullRequest {
        SidebarPullRequestBadge(badge: pullRequest).equatable()
      }
      if let context = row.context {
        SidebarContextDial(usage: context).equatable()
      }
      if !row.agents.isEmpty {
        SidebarAgentStack(agents: row.agents).equatable()
      }
      if !row.backgroundCommands.isEmpty {
        SidebarBackgroundWorkIndicator(commands: row.backgroundCommands).equatable()
      }
      if !row.runningScriptTints.isEmpty || row.hasUnread {
        ZStack {
          if !row.runningScriptTints.isEmpty {
            SidebarScriptPingDot(tints: row.runningScriptTints, size: 6, showsSolidCenter: !row.hasUnread)
          }
          if row.hasUnread {
            wrapUnread(SidebarUnreadDot(count: row.unreadCount)).zIndex(1)
          }
        }
        .transition(.blurReplace)
      }
    }
    // The title takes the squeeze under narrow widths, not the counters.
    .fixedSize(horizontal: true, vertical: false)
  }
}
