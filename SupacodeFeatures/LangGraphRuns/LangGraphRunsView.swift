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
          RunListContent(
            runs: store.runs,
            projects: store.projects,
            hasLoaded: store.runsLoaded,
            error: store.listError,
            pendingRunID: store.pendingLgvizRunID,
            onSelect: { store.send(.runTapped($0)) }
          )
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
