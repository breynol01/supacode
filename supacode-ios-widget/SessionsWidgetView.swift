import AppIntents
import SupacodeRemoteKit
import SupacodeUI
import SwiftUI
import WidgetKit

struct SessionsWidgetView: View {
  let entry: SessionsEntry
  @Environment(\.widgetFamily) private var family

  private var layout: SessionsLayout { SessionsLayout(family) }

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .containerBackground(.fill.tertiary, for: .widget)
      .widgetURL(RemoteDeepLink.list.url)
  }

  @ViewBuilder private var content: some View {
    if let summary = entry.content.summary {
      VStack(alignment: .leading, spacing: 6) {
        SessionsHeader(summary: summary, isStale: entry.content.status == .unreachable)
        if summary.rows.isEmpty {
          SessionsMessage(title: "All quiet", symbol: "checkmark.circle", detail: "No agents are open.")
        } else {
          SessionsList(summary: summary, layout: layout, now: entry.date)
            .opacity(entry.content.status == .unreachable ? 0.55 : 1)
        }
      }
    } else if entry.content.status == .needsSetup {
      SessionsMessage(
        title: "Not connected", symbol: "macbook.and.iphone", detail: "Open Supacode Remote to connect to your Mac.")
    } else {
      VStack(alignment: .trailing) {
        RefreshButton()
        SessionsMessage(title: "Can’t reach Mac", symbol: "wifi.slash", detail: "Check that it’s awake and online.")
      }
    }
  }
}

/// How many rows a family aims for; fewer show when the text is larger.
struct SessionsLayout {
  var rows: Int
  var columns = 1
  var showsDetail = true

  init(_ family: WidgetFamily) {
    switch family {
    case .systemLarge: self.init(rows: 7)
    case .systemExtraLarge: self.init(rows: 7, columns: 2)
    default:
      if #available(iOS 27.0, *), family == .systemExtraLargePortrait {
        self.init(rows: 14)
      } else {
        self.init(rows: 4, showsDetail: false)
      }
    }
  }

  private init(rows: Int, columns: Int = 1, showsDetail: Bool = true) {
    self.rows = rows
    self.columns = columns
    self.showsDetail = showsDetail
  }
}

private struct SessionsHeader: View {
  let summary: WidgetSummary
  let isStale: Bool

  var body: some View {
    HStack(spacing: 6) {
      ViewThatFits(in: .horizontal) {
        Text(title(includingWorking: true))
        Text(title(includingWorking: false))
      }
        .font(.subheadline.weight(.semibold))
        .widgetAccentable()
        .layoutPriority(1)
      Spacer(minLength: 4)
      Group {
        if isStale {
          // The time is what matters; the words go first when it's tight.
          ViewThatFits(in: .horizontal) {
            Text("Can’t reach Mac · \(summary.updatedAt, style: .time)")
            Text("\(Image(systemName: "wifi.slash")) \(summary.updatedAt, style: .time)")
            Image(systemName: "wifi.slash")
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Text("Can’t reach Mac. Last updated \(summary.updatedAt, style: .time)"))
        } else {
          Text(summary.updatedAt, style: .time)
            .accessibilityLabel(Text("Updated \(summary.updatedAt, style: .time)"))
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      RefreshButton()
    }
    .lineLimit(1)
  }

  /// "1 needs you · 3 your turn · 2 working".
  private func title(includingWorking: Bool) -> String {
    var parts: [String] = []
    if summary.needsYouCount > 0 {
      parts.append(summary.needsYouCount == 1 ? "1 needs you" : "\(summary.needsYouCount) need you")
    }
    if summary.yourTurnCount > 0 { parts.append("\(summary.yourTurnCount) your turn") }
    if summary.workingCount > 0, includingWorking || parts.isEmpty { parts.append("\(summary.workingCount) working") }
    // With no rows, the message below says it.
    if parts.isEmpty { return summary.rows.isEmpty ? "Sessions" : "All quiet" }
    return parts.joined(separator: " · ")
  }
}

private struct RefreshButton: View {
  var body: some View {
    Button(intent: RefreshSessionsIntent()) {
      Image(systemName: "arrow.clockwise")
        .font(.caption.weight(.semibold))
        .padding(4)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .accessibilityLabel("Refresh")
  }
}

private struct SessionsList: View {
  let summary: WidgetSummary
  let layout: SessionsLayout
  let now: Date

  var body: some View {
    // The most rows that fit: larger text or a smaller phone shows fewer.
    ViewThatFits(in: .vertical) {
      ForEach(Array((1...layout.rows).reversed()), id: \.self) { rows in
        list(rowsPerColumn: rows)
      }
    }
  }

  private func list(rowsPerColumn: Int) -> some View {
    let (rows, overflow) = summary.fitting(rowsPerColumn * layout.columns)
    return VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .top, spacing: 16) {
        ForEach(0..<layout.columns, id: \.self) { column in
          VStack(spacing: layout.showsDetail ? 6 : 4) {
            ForEach(rows.dropFirst(column * rowsPerColumn).prefix(rowsPerColumn)) { row in
              SessionRow(row: row, showsDetail: layout.showsDetail, now: now)
            }
          }
          .frame(maxWidth: .infinity)
        }
      }
      if overflow > 0 {
        Text("+\(overflow) more")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
  }
}

private struct SessionRow: View {
  let row: WidgetSummary.Row
  let showsDetail: Bool
  let now: Date
  @ScaledMetric(relativeTo: .footnote) private var symbolWidth: CGFloat = 18
  /// At the largest text sizes the name wins: the symbol alone shows the state.
  @Environment(\.dynamicTypeSize.isAccessibilitySize) private var isCompact

  var body: some View {
    Link(destination: row.link.url) {
      HStack(spacing: 8) {
        Image(systemName: row.state.symbol)
          .foregroundStyle(row.state.style)
          .font(.footnote)
          .frame(width: symbolWidth)
          .widgetAccentable()
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text(row.title)
            .font(.footnote.weight(row.state.needsYou ? .semibold : .regular))
          if showsDetail { detail }
        }
        Spacer(minLength: 4)
        status
      }
      .lineLimit(1)
      .contentShape(.rect)
    }
    .accessibilityElement(children: .combine)
    .accessibilityHint("Opens the session")
  }

  private var detail: some View {
    HStack(spacing: 6) {
      if row.unreadCount > 0 { SidebarUnreadDot(count: row.unreadCount) }
      if let repository = row.repositoryName { Text(repository) }
      if let pullRequest = row.pullRequest, !isCompact { Text(pullRequest).fixedSize() }
      if let percent = row.contextPercent {
        SidebarContextDial(usage: .init(percent: percent)).fixedSize()
      }
    }
    .font(.caption2)
    .foregroundStyle(.secondary)
  }

  private var status: some View {
    HStack(spacing: 4) {
      if row.isPinned {
        Image(systemName: "pin.fill").imageScale(.small).accessibilityLabel("Pinned")
      }
      if !isCompact { Text(row.state.label) }
      if let since = row.since, row.state != .idle {
        Text(WidgetAge.text(since: since, now: now))
          .monospacedDigit()
      }
    }
    .fixedSize()
    .accessibilityElement(children: .combine)
    .accessibilityLabel(statusLabel)
    .font(.caption)
    .foregroundStyle(row.state.needsYou ? row.state.style : AnyShapeStyle(.secondary))
  }
}

extension SessionRow {
  /// Spoken in full whatever the text size hides.
  private var statusLabel: Text {
    var label = Text(row.state.label)
    if let since = row.since, row.state != .idle {
      label = Text("\(label), \(WidgetAge.text(since: since, now: now))")
    }
    return row.isPinned ? Text("\(label), Pinned") : label
  }
}

private struct SessionsMessage: View {
  let title: LocalizedStringKey
  let symbol: String
  let detail: LocalizedStringKey

  var body: some View {
    VStack(spacing: 4) {
      Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).widgetAccentable()
      Text(title).font(.headline)
      Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .combine)
  }
}

extension WidgetSummary.State {
  /// Shapes differ, not only colors: tinted Home Screens drop the colors.
  var symbol: String {
    switch self {
    case .waiting: "exclamationmark.bubble.fill"
    case .error: "xmark.octagon.fill"
    case .yourTurn: "checkmark.circle.fill"
    case .working: "circle.dotted"
    case .idle: "moon.zzz"
    }
  }

  var label: LocalizedStringKey {
    switch self {
    case .waiting: "Waiting for you"
    case .error: "Error"
    case .yourTurn: "Your turn"
    case .working: "Working"
    case .idle: "Idle"
    }
  }

  var style: AnyShapeStyle {
    switch self {
    case .waiting: AnyShapeStyle(.orange)
    case .error: AnyShapeStyle(.red)
    case .yourTurn: AnyShapeStyle(.green)
    case .working: AnyShapeStyle(.blue)
    case .idle: AnyShapeStyle(.secondary)
    }
  }
}
