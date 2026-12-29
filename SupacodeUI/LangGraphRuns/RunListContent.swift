import SupacodeRemoteKit
import SwiftUI

/// Fork (LangGraph runs): recent LangGraph runs, grouped by LangSmith project.
public struct RunListContent: View {
  let runs: [LangSmithRun]
  let projects: [LangSmithProject]
  let hasLoaded: Bool
  let error: String?
  let pendingRunID: String?
  /// Why the list may be empty, when it is limited (a worktree or repo).
  let emptyDetail: String?
  let onSelect: (LangSmithRun) -> Void

  public init(
    runs: [LangSmithRun],
    projects: [LangSmithProject],
    hasLoaded: Bool,
    error: String?,
    pendingRunID: String?,
    emptyDetail: String? = nil,
    onSelect: @escaping (LangSmithRun) -> Void
  ) {
    self.runs = runs
    self.projects = projects
    self.hasLoaded = hasLoaded
    self.error = error
    self.pendingRunID = pendingRunID
    self.emptyDetail = emptyDetail
    self.onSelect = onSelect
  }

  public var body: some View {
    List {
      if let error {
        Label(error, systemImage: "exclamationmark.triangle")
          .font(.footnote)
          .foregroundStyle(.red)
      }
      if let pendingRunID {
        Label {
          VStack(alignment: .leading) {
            Text("Waiting for run")
            Text(pendingRunID).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
          }
        } icon: {
          ProgressView().controlSize(.small)
        }
      }
      ForEach(sections, id: \.project) { section in
        Section(section.title) {
          ForEach(section.runs) { run in
            Button { onSelect(run) } label: { RunRow(run: run) }
              .buttonStyle(.plain)
              .help("Show \(run.name)")
          }
        }
      }
    }
    .overlay {
      if !hasLoaded {
        ProgressView("Loading runs…")
      } else if runs.isEmpty, error == nil, pendingRunID == nil {
        ContentUnavailableView(
          "No recent runs", systemImage: "point.3.connected.trianglepath.dotted",
          description: Text(emptyDetail ?? "LangGraph runs traced to LangSmith in the last three days show up here."))
      }
    }
  }

  private struct RunSection {
    var project: String
    var title: String
    var runs: [LangSmithRun]
  }

  /// Projects in the order of their newest run.
  private var sections: [RunSection] {
    var order: [String] = []
    var grouped: [String: [LangSmithRun]] = [:]
    for run in runs {
      let project = run.projectID ?? ""
      if grouped[project] == nil { order.append(project) }
      grouped[project, default: []].append(run)
    }
    return order.map { id in
      RunSection(project: id, title: projects.first { $0.id == id }?.name ?? "Runs", runs: grouped[id] ?? [])
    }
  }
}

struct RunRow: View {
  let run: LangSmithRun

  var body: some View {
    HStack(spacing: 10) {
      RunStatusGlyph(status: run.status, isLive: run.isLive)
      VStack(alignment: .leading, spacing: 2) {
        Text(run.name).lineLimit(1)
        HStack(spacing: 6) {
          if let start = run.startTime {
            Text(start, format: .relative(presentation: .named))
            if let end = run.endTime {
              Text(RunFormat.duration(end.timeIntervalSince(start)))
            }
          }
          if let graph = run.metadata.graphName, graph != run.name {
            Text(graph).foregroundStyle(.tertiary)
          }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .contentShape(.rect)
  }
}

/// What a tapped node did, with a way into LangSmith for the full trace.
public struct NodeSummaryContent: View {
  let node: RunGraph.Node
  let now: Date
  let langSmithURL: URL?

  public init(node: RunGraph.Node, now: Date, langSmithURL: URL?) {
    self.node = node
    self.now = now
    self.langSmithURL = langSmithURL
  }

  public var body: some View {
    Form {
      Section {
        LabeledContent("Status") {
          Label(RunFormat.stateName(node.state), systemImage: "circle.fill")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(RunFormat.tint(node.state))
        }
        if node.visits > 0 {
          LabeledContent("Time in node", value: RunFormat.duration(node.elapsed(now: now)))
        }
        if node.visits > 1 {
          LabeledContent("Runs", value: "\(node.visits)")
        }
        if let models = RunFormat.models(node) {
          LabeledContent("Model", value: models)
        }
        if node.tokens > 0 {
          LabeledContent("Tokens", value: node.tokens.formatted())
        }
        if node.cost > 0 {
          LabeledContent("Cost", value: RunFormat.cost(node.cost))
        }
      } header: {
        Text(node.label)
      }
      if let error = node.error {
        Section("Error") {
          Text(error).font(.callout.monospaced()).textSelection(.enabled)
        }
      }
      if let langSmithURL {
        Section {
          Link(destination: langSmithURL) {
            Label("Open in LangSmith", systemImage: "arrow.up.right.square")
          }
          .help("Open this node's run in LangSmith for its inputs, outputs and LLM calls")
        }
      }
    }
    .formStyle(.grouped)
  }
}

/// Pasting a LangSmith API key. It's stored in this device's Keychain.
public struct LangSmithKeyForm: View {
  @Binding var draft: String
  let error: String?
  let isSaving: Bool
  let hasKey: Bool
  let onSave: () -> Void
  let onForget: () -> Void

  public init(
    draft: Binding<String>,
    error: String?,
    isSaving: Bool,
    hasKey: Bool,
    onSave: @escaping () -> Void,
    onForget: @escaping () -> Void
  ) {
    _draft = draft
    self.error = error
    self.isSaving = isSaving
    self.hasKey = hasKey
    self.onSave = onSave
    self.onForget = onForget
  }

  public var body: some View {
    Form {
      Section {
        SecureField("lsv2_…", text: $draft)
          .textContentType(.password)
          .autocorrectionDisabled()
          .onSubmit(onSave)
        Button {
          onSave()
        } label: {
          if isSaving {
            ProgressView().controlSize(.small)
          } else {
            Text(hasKey ? "Replace Key" : "Save Key")
          }
        }
        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
        .help("Check the key with LangSmith and save it in this device's Keychain")
        if let error {
          Text(error).font(.footnote).foregroundStyle(.red)
        }
      } header: {
        Text("LangSmith API key")
      } footer: {
        Text("Runs are read straight from LangSmith. The key stays in this device's Keychain; add it once on each device.")
      }
      if hasKey {
        Section {
          Button("Forget Key", role: .destructive, action: onForget)
            .help("Remove the LangSmith key from this device")
        }
      }
    }
    .formStyle(.grouped)
  }
}
