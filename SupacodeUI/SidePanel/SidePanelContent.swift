import SupacodeRemoteKit
import SwiftUI

/// Fork (shared Claude panel): the Claude Code sidebar mod's panel as native
/// sections. Empty sections are hidden. Values in, closures out (no TCA here):
/// `SidePanelView` in SupacodeFeatures binds it to `SidePanelFeature` for the
/// Mac inspector and the iOS companion alike.
public struct SidePanelContent: View {
  let panel: SidePanel?
  let error: String?
  let hasLoaded: Bool
  let updatingHumans: Set<SidePanel.HumanTask.ID>
  let onDone: (SidePanel.HumanTask.ID) -> Void
  let onDrop: (SidePanel.HumanTask.ID) -> Void

  public init(
    panel: SidePanel?,
    error: String?,
    hasLoaded: Bool,
    updatingHumans: Set<SidePanel.HumanTask.ID>,
    onDone: @escaping (SidePanel.HumanTask.ID) -> Void,
    onDrop: @escaping (SidePanel.HumanTask.ID) -> Void
  ) {
    self.panel = panel
    self.error = error
    self.hasLoaded = hasLoaded
    self.updatingHumans = updatingHumans
    self.onDone = onDone
    self.onDrop = onDrop
  }

  public var body: some View {
    List {
      if let error {
        Label(error, systemImage: "exclamationmark.triangle")
          .font(.footnote)
          .foregroundStyle(.red)
      }
      if let panel {
        sections(panel)
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { contextFooter }
    .overlay {
      if !hasLoaded {
        ProgressView("Loading panel…")
      } else if panel == nil {
        ContentUnavailableView(
          "Nothing to show yet", systemImage: "checklist",
          description: Text("The panel fills in as Claude Code plans, works and asks you for things."))
      }
    }
  }

  @ViewBuilder
  private func sections(_ panel: SidePanel) -> some View {
    if let issues = panel.jira, !issues.isEmpty {
      Section("Jira") {
        ForEach(issues) { JiraRow(issue: $0) }
      }
    }
    if !panel.listedDrafts.isEmpty {
      Section("Drafts") {
        ForEach(panel.listedDrafts) { DraftRow(draft: $0) }
      }
    }
    if let goal = panel.goal, let condition = goal.condition, goal.status != "cleared" {
      Section("Goal") {
        VStack(alignment: .leading, spacing: 4) {
          Label(condition, systemImage: Self.goalIcon(goal.status))
          if let reason = goal.lastReason, !reason.isEmpty {
            Text(reason).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
    if !panel.openHumans.isEmpty {
      Section("Your move") {
        ForEach(panel.openHumans) { item in
          HumanRow(item: item, isUpdating: updatingHumans.contains(item.id), onDone: onDone, onDrop: onDrop)
        }
      }
    }
    if let tasks = panel.tasks, !tasks.isEmpty {
      Section("Tasks") {
        ForEach(tasks) { task in
          Label {
            Text(task.status == "in_progress" ? (task.activeForm ?? task.title ?? "") : (task.title ?? ""))
              .foregroundStyle(task.status == "completed" ? .secondary : .primary)
          } icon: {
            Image(systemName: Self.taskIcon(task.status))
              .foregroundStyle(task.status == "in_progress" ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          }
        }
      }
    }
    if let plan = panel.plan, let text = plan.text, !text.isEmpty {
      Section("Plan") {
        DisclosureGroup {
          MarkdownBlocksView(text, droppingTitle: Self.planTitle(plan, text: text))
            .font(.callout)
            .textSelection(.enabled)
        } label: {
          HStack {
            Text(Self.planTitle(plan, text: text)).lineLimit(2)
            Spacer()
            if let status = plan.status {
              Text(status.capitalized).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    if !panel.runningJobs.isEmpty {
      Section("Running") {
        ForEach(panel.runningJobs) { job in
          Label(job.label ?? job.kind ?? "", systemImage: Self.jobIcon(job.kind))
        }
      }
    }
    if let files = panel.files, !files.isEmpty {
      Section {
        // A drawer: collapsed to a one-line summary until opened.
        DisclosureGroup {
          ForEach(files) { file in
            HStack {
              Text(Self.shortPath(file.path, cwd: panel.cwd))
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.head)
              Spacer()
              SidebarDiffStatsBadge(
                diff: SidebarRowPresentation.DiffStats(added: file.added ?? 0, removed: file.removed ?? 0))
            }
          }
        } label: {
          HStack {
            Text(files.count == 1 ? "1 file changed" : "\(files.count) files changed")
            Spacer()
            SidebarDiffStatsBadge(
              diff: SidebarRowPresentation.DiffStats(
                added: files.reduce(0) { $0 + ($1.added ?? 0) },
                removed: files.reduce(0) { $0 + ($1.removed ?? 0) }))
          }
        }
        .accessibilityIdentifier("side-files")
      }
    }
  }

  /// Context fill, pinned under the list so it stays visible while scrolling.
  @ViewBuilder
  private var contextFooter: some View {
    if let context = panel?.context, let percent = context.percent {
      HStack(spacing: 8) {
        SidebarContextDial(usage: SidebarRowPresentation.ContextUsage(percent: Int(percent.rounded())))
        Text("Context")
        Spacer()
        if let tokens = context.tokens, let window = context.window {
          Text("\(Self.tokenCount(tokens)) / \(Self.tokenCount(window))")
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
      .font(.footnote)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity)
      .background(.bar)
      .overlay(alignment: .top) { Divider() }
    }
  }

  /// 90000 -> "90k", 1200000 -> "1.2M".
  public static func tokenCount(_ value: Int) -> String {
    if value >= 1_000_000 {
      let millions = Double(value) / 1_000_000
      return millions.rounded() == millions ? "\(Int(millions))M" : String(format: "%.1fM", millions)
    }
    if value >= 1000 { return "\(Int((Double(value) / 1000).rounded()))k" }
    return "\(value)"
  }

  // MARK: Formatting.

  public static func goalIcon(_ status: String?) -> String {
    switch status {
    case "met": "checkmark.seal"
    case "impossible": "xmark.seal"
    default: "scope"
    }
  }

  public static func taskIcon(_ status: String?) -> String {
    switch status {
    case "completed": "checkmark.circle.fill"
    case "in_progress": "circle.dotted.circle"
    default: "circle"
    }
  }

  public static func jobIcon(_ kind: String?) -> String {
    switch kind {
    case "shell": "terminal"
    case "workflow": "flowchart"
    default: "person.2"
    }
  }

  /// The plan's title, or its first heading when the mod left it empty.
  public static func planTitle(_ plan: SidePanel.Plan, text: String) -> String {
    if let title = plan.title, !title.isEmpty { return title }
    let heading = text.split(separator: "\n").first { $0.hasPrefix("#") }
    return heading.map { $0.drop { $0 == "#" || $0 == " " } }.map(String.init) ?? "Plan"
  }

  public static func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }

  public enum JiraTone: Equatable {
    case todo, inProgress, done
  }

  public static func jiraTone(_ statusCategory: String?) -> JiraTone {
    switch statusCategory {
    case "done": .done
    case "indeterminate": .inProgress
    default: .todo
    }
  }

  public static func shortPath(_ path: String, cwd: String?) -> String {
    guard let cwd, path.hasPrefix(cwd + "/") else { return path }
    return String(path.dropFirst(cwd.count + 1))
  }
}

/// A "Your move" item: a checkbox to click or tap (done), with Drop for a step
/// that no longer applies (swipe on iOS, context menu everywhere).
struct HumanRow: View {
  let item: SidePanel.HumanTask
  let isUpdating: Bool
  let onDone: (SidePanel.HumanTask.ID) -> Void
  let onDrop: (SidePanel.HumanTask.ID) -> Void
  @State private var isHovered = false

  var body: some View {
    Button {
      onDone(item.id)
    } label: {
      HStack(alignment: .firstTextBaseline) {
        // Hover previews the tick, so the checkbox reads as clickable at rest
        // and when pointed at.
        Image(systemName: isHovered ? "checkmark.circle" : "circle")
          .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title ?? "")
          if let detail = item.detail, !detail.isEmpty {
            Text(detail).font(.caption).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
        if isUpdating { ProgressView().controlSize(.small) }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(isUpdating)
    .onHover { isHovered = $0 }
    .swipeActions(edge: .trailing) {
      Button("Drop", systemImage: "xmark") { onDrop(item.id) }
        .tint(.gray)
        .help("Drop this step: it no longer applies")
    }
    .swipeActions(edge: .leading) {
      Button("Done", systemImage: "checkmark") { onDone(item.id) }
        .tint(.green)
        .help("Mark this step done")
    }
    .contextMenu {
      Button("Mark Done", systemImage: "checkmark") { onDone(item.id) }
      Button("Drop", systemImage: "xmark") { onDrop(item.id) }
    }
    .help("Mark this step done")
    .accessibilityLabel(item.title ?? "")
    .accessibilityHint("Marks this step done. Swipe or open the context menu to drop it.")
    .accessibilityIdentifier("side-human-\(item.id)")
  }
}

/// A Jira issue: the key (opens Jira), its status, the due date; the summary
/// under it, then priority and assignee as space allows.
struct JiraRow: View {
  let issue: SidePanel.JiraIssue

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        if let link = issue.link {
          Link(issue.key, destination: link)
            .font(.body.monospaced())
            .help("Open \(issue.key) in Jira")
            .accessibilityIdentifier("side-jira-\(issue.key)")
        } else {
          Text(issue.key).font(.body.monospaced())
        }
        if let status = issue.status {
          JiraStatusPill(status: status, tone: SidePanelContent.jiraTone(issue.statusCategory))
        }
        Spacer(minLength: 0)
        if let due = issue.dueDate {
          Text(due, format: .dateTime.month(.abbreviated).day())
            .font(.caption)
            .foregroundStyle(issue.isOverdue(now: .now) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .help(issue.isOverdue(now: .now) ? "Overdue" : "Due date")
        }
      }
      if let summary = issue.summary, !summary.isEmpty {
        Text(summary).lineLimit(2)
      } else if let error = issue.error {
        Text(error).font(.caption).foregroundStyle(.secondary)
      }
      let meta = [issue.priority, issue.assignee].compactMap { $0 }.filter { !$0.isEmpty }
      if !meta.isEmpty {
        Text(meta.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
  }
}

/// A Gmail draft: the subject opens it (where the host's opener says), with
/// Unsent or Sent beside it; the recipient and, while unsent, the opening
/// line under it. The context menu opens it somewhere else or copies the link.
struct DraftRow: View {
  let draft: SidePanel.EmailDraft
  @Environment(\.emailDraftOpener) private var opener
  /// Bumped after a remembered choice, so the row re-reads where it opens.
  @State private var choiceVersion = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: draft.isSent ? "checkmark.circle.fill" : "envelope")
          .foregroundStyle(draft.isSent ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
          .accessibilityHidden(true)
        openControl
          .lineLimit(2)
        Spacer(minLength: 0)
        status
      }
      if let to = draft.to, !to.isEmpty {
        Text("To: \(to)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      if !draft.isSent, let snippet = draft.snippet, !snippet.isEmpty {
        Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
      if let error = draft.error {
        Text(error).font(.caption).foregroundStyle(.secondary)
      }
    }
    .id(choiceVersion)
    .contextMenu { menuItems }
    .accessibilityIdentifier("side-draft-\(draft.id)")
  }

  @ViewBuilder
  private var openControl: some View {
    if let opener {
      if let target = opener.resolved(draft) {
        Button(draft.title) { opener.open(draft, target, false) }
          .draftLinkStyle()
          .help("Open this draft in \(target.title)")
      } else {
        Menu(draft.title) { targetButtons(opener) }
          .menuStyle(.button)
          .draftLinkStyle()
          .help("Choose where to open this draft; it is remembered")
      }
    } else if let link = draft.link {
      Link(draft.title, destination: link).help("Open this draft in Gmail")
    } else {
      Text(draft.title)
    }
  }

  @ViewBuilder
  private var status: some View {
    if draft.isSent {
      Group {
        if let sent = draft.sentDate {
          Text("Sent \(sent, format: .relative(presentation: .named))")
        } else {
          Text("Sent")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .help("Sent from Gmail")
    } else {
      Text("Unsent")
        .font(.caption.weight(.medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .foregroundStyle(.orange)
        .background(.orange.opacity(0.15), in: .capsule)
        .help("Waiting for you to review and send it in Gmail")
    }
  }

  @ViewBuilder
  private var menuItems: some View {
    if let opener {
      Menu("Open In") { targetButtons(opener) }
    }
    if let link = draft.link {
      Button("Copy Link", systemImage: "doc.on.doc") { Self.copy(link.absoluteString) }
    }
  }

  @ViewBuilder
  private func targetButtons(_ opener: EmailDraftOpener) -> some View {
    ForEach(opener.targets(draft)) { target in
      Button(target.title, systemImage: target.systemImage) {
        opener.open(draft, target, true)
        choiceVersion += 1
      }
    }
  }

  private static func copy(_ text: String) {
    #if os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #else
      UIPasteboard.general.string = text
    #endif
  }
}

extension View {
  /// A draft's subject reads as a link: the link style on the Mac, borderless tint on the phone.
  @ViewBuilder
  fileprivate func draftLinkStyle() -> some View {
    #if os(macOS)
      buttonStyle(.link)
    #else
      buttonStyle(.borderless)
    #endif
  }
}

struct JiraStatusPill: View {
  let status: String
  let tone: SidePanelContent.JiraTone

  var body: some View {
    Text(status)
      .font(.caption.weight(.medium))
      .lineLimit(1)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .foregroundStyle(color)
      .background(color.opacity(0.15), in: .capsule)
  }

  private var color: Color {
    switch tone {
    case .done: .green
    case .inProgress: .blue
    case .todo: .secondary
    }
  }
}
