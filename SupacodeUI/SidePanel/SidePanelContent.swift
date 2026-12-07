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
          Text(Self.markdown(text))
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
      Section("Files changed") {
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
      }
    }
    if let percent = panel.context?.percent {
      Section("Context") {
        SidebarContextDial(usage: SidebarRowPresentation.ContextUsage(percent: Int(percent.rounded())))
      }
    }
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
