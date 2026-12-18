import ComposableArchitecture
import SupacodeWatchKit
import SwiftUI

/// "Waiting on you": every pending prompt across worktrees.
struct WaitingListView: View {
  @Bindable var store: StoreOf<WatchAppFeature>
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    NavigationStack {
      WaitingListContent(
        prompts: Array(store.prompts),
        isLoading: store.isLoading,
        onSelect: { store.send(.promptSelected($0)) },
        onRefresh: { store.send(.refresh) }
      )
      .navigationTitle("Waiting on you")
      .navigationDestination(item: $store.selectedPromptID.sending(\.promptSelected)) { promptID in
        PromptDetailView(store: store, promptID: promptID)
      }
    }
    .alert(
      store.notice ?? "",
      isPresented: Binding(
        get: { store.notice != nil },
        set: { isPresented in
          if !isPresented { store.send(.noticeDismissed) }
        }
      )
    ) {
      Button("OK") {}
    }
    .task { await store.send(.task).finish() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { store.send(.refresh) }
    }
  }
}
