import ComposableArchitecture
import SupacodeRemoteKit
import SupacodeUI
import SwiftUI

/// Fork (remote pager): the `/side` panel as native sections, one page of the
/// worktree pager. Empty sections are hidden, as on the Mac.
struct SidePanelView: View {
  let store: StoreOf<SidePanelFeature>

  var body: some View {
    List {
      if let error = store.error {
        Label(error, systemImage: "exclamationmark.triangle")
          .font(.footnote)
          .foregroundStyle(.red)
      }
      if let panel = store.panel {
        sections(panel)
      }
    }
    .overlay {
      if !store.hasLoaded {
        ProgressView("Loading panel…")
      } else if store.panel == nil {
        ContentUnavailableView(
          "Nothing to show yet", systemImage: "sidebar.right",
          description: Text("The panel fills in as Claude Code plans, works and asks you for things."))
      }
    }
    .task { await store.send(.task).finish() }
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
          let isUpdating = store.updatingHumans.contains(item.id)
          Button {
            store.send(.humanTapped(item.id))
          } label: {
            HStack(alignment: .firstTextBaseline) {
              VStack(alignment: .leading, spacing: 2) {
                Label(item.title ?? "", systemImage: "circle")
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
          .swipeActions(edge: .trailing) {
            Button("Drop", systemImage: "xmark") { store.send(.humanDropped(item.id)) }
              .tint(.gray)
              .help("Drop this step: it no longer applies")
          }
          .swipeActions(edge: .leading) {
            Button("Done", systemImage: "checkmark") { store.send(.humanTapped(item.id)) }
              .tint(.green)
              .help("Mark this step done")
          }
          .help("Mark this step done")
          .accessibilityHint("Marks this step done on the Mac. Swipe for Drop.")
          .accessibilityIdentifier("side-human-\(item.id)")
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

  static func goalIcon(_ status: String?) -> String {
    switch status {
    case "met": "checkmark.seal"
    case "impossible": "xmark.seal"
    default: "scope"
    }
  }

  static func taskIcon(_ status: String?) -> String {
    switch status {
    case "completed": "checkmark.circle.fill"
    case "in_progress": "circle.dotted.circle"
    default: "circle"
    }
  }

  static func jobIcon(_ kind: String?) -> String {
    switch kind {
    case "shell": "terminal"
    case "workflow": "flowchart"
    default: "person.2"
    }
  }

  /// The plan's title, or its first heading when the mod left it empty.
  static func planTitle(_ plan: SidePanel.Plan, text: String) -> String {
    if let title = plan.title, !title.isEmpty { return title }
    let heading = text.split(separator: "\n").first { $0.hasPrefix("#") }
    return heading.map { $0.drop { $0 == "#" || $0 == " " } }.map(String.init) ?? "Plan"
  }

  static func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }

  static func shortPath(_ path: String, cwd: String?) -> String {
    guard let cwd, path.hasPrefix(cwd + "/") else { return path }
    return String(path.dropFirst(cwd.count + 1))
  }
}
