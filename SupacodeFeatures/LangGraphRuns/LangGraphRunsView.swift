import ComposableArchitecture
import SupacodeRemoteKit
import SupacodeUI
import SwiftUI

/// Fork (LangGraph runs): the run list and the live graph, bound to
/// `LangGraphRunsFeature`. The Mac's LangGraph inspector pane and Supacode
/// Remote's Runs screen both draw this. It polls only while on screen.
public struct LangGraphRunsView: View {
  @Bindable var store: StoreOf<LangGraphRunsFeature>
  /// Set when presented modally (Supacode Remote): adds a Done button.
  let onClose: (() -> Void)?

  public init(store: StoreOf<LangGraphRunsFeature>, onClose: (() -> Void)? = nil) {
    self.store = store
    self.onClose = onClose
  }

  public var body: some View {
    NavigationStack {
      Group {
        if store.hasAPIKey == false {
          keyForm
        } else {
          VStack(spacing: 0) {
            if let scope = store.worktreeScope {
              scopePicker(scope)
            }
            RunListContent(
              runs: store.runs,
              projects: store.projects,
              hasLoaded: store.runsLoaded,
              error: store.listError,
              pendingRunID: store.pendingLgvizRunID,
              emptyDetail: emptyDetail,
              onSelect: { store.send(.runTapped($0)) }
            )
          }
        }
      }
      .navigationTitle("LangGraph Runs")
      .toolbar {
        if let onClose {
          ToolbarItem(placement: .cancellationAction) {
            Button("Done", action: onClose)
              .help("Close LangGraph runs")
          }
        }
        ToolbarItem(placement: .primaryAction) {
          Button {
            store.send(.keyFormShown(true))
          } label: {
            Label("LangSmith Key", systemImage: "key")
          }
          .help("Add or replace the LangSmith API key on this device")
        }
      }
      .navigationDestination(
        isPresented: Binding(
          get: { store.selection != nil },
          set: { if !$0 { store.send(.closeRun) } }
        )
      ) {
        runDetail
      }
      .sheet(isPresented: Binding(get: { store.showsKeyForm && store.hasAPIKey == true }, set: { store.send(.keyFormShown($0)) })) {
        NavigationStack {
          keyForm
            .navigationTitle("LangSmith")
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Done") { store.send(.keyFormShown(false)) }
                  .help("Close")
              }
            }
        }
        .frame(minWidth: 320, minHeight: 260)
      }
    }
    .task { await store.send(.task).finish() }
  }

  /// This worktree's runs, or its whole repo's.
  private func scopePicker(_ scope: LangGraphRunsFeature.Scope) -> some View {
    Picker("Show runs for", selection: $store.scopeLevel.sending(\.scopeLevelChanged)) {
      Text(scope.branch ?? "This worktree").tag(LangGraphRunsFeature.ScopeLevel.worktree)
      Text(scope.repo).tag(LangGraphRunsFeature.ScopeLevel.repo)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .help("Show runs for this worktree's branch, or for its whole repo")
    .padding(.horizontal)
    .padding(.vertical, 6)
  }

  private var emptyDetail: String? {
    guard let scope = store.worktreeScope else { return nil }
    let target = store.scopeLevel == .worktree && scope.branch != nil ? "branch \(scope.branch ?? "")" : scope.repo
    return "No LangGraph runs tagged with \(target) in the last three days. Runs carry their repo and branch from today on."
  }

  private var keyForm: some View {
    LangSmithKeyForm(
      draft: $store.keyDraft.sending(\.keyDraftChanged),
      error: store.keyError,
      isSaving: store.isSavingKey,
      hasKey: store.hasAPIKey == true,
      onSave: { store.send(.saveKeyTapped) },
      onForget: { store.send(.forgetKeyTapped) }
    )
  }

  private var runDetail: some View {
    RunGraphContent(
      graph: store.graph,
      error: store.traceError,
      selectedNodeID: store.selectedNodeID,
      onSelectNode: { store.send(.nodeTapped($0)) }
    )
    .navigationTitle(store.selection?.title ?? "Run")
    #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      if let url = store.state.langSmithURL(nodeID: nil) {
        ToolbarItem(placement: .primaryAction) {
          Link(destination: url) {
            Label("Open in LangSmith", systemImage: "arrow.up.right.square")
          }
          .help("Open the whole run in LangSmith")
        }
      }
    }
    .popover(
      isPresented: Binding(get: { store.selectedNode != nil }, set: { if !$0 { store.send(.nodeTapped(nil)) } })
    ) {
      if let node = store.selectedNode {
        TimelineView(.periodic(from: .now, by: node.state == .running ? 1 : 3600)) { context in
          NodeSummaryContent(node: node, now: context.date, langSmithURL: store.state.langSmithURL(nodeID: node.id))
        }
        .frame(minWidth: 280, idealWidth: 320, minHeight: 240)
        .presentationCompactAdaptation(.sheet)
        .presentationDetents([.medium, .large])
      }
    }
    .task(id: store.selection?.traceID) {
      guard store.selection != nil else { return }
      await store.send(.traceTask).finish()
    }
  }
}
