import ComposableArchitecture
import SupacodeRemoteKit
import SupacodeUI
import SwiftUI

/// Fork (shared Claude panel): `SidePanelContent` bound to `SidePanelFeature`.
/// The Mac inspector, the phone's chat inspector and the phone's pager page
/// all draw this.
public struct SidePanelView: View {
  let store: StoreOf<SidePanelFeature>
  /// Off when the host keeps the store polling elsewhere (the Mac polls for
  /// the toolbar badge while the inspector is closed).
  let drivesPolling: Bool

  public init(store: StoreOf<SidePanelFeature>, drivesPolling: Bool = true) {
    self.store = store
    self.drivesPolling = drivesPolling
  }

  public var body: some View {
    SidePanelContent(
      panel: store.panel,
      error: store.humanError ?? store.error,
      hasLoaded: store.hasLoaded,
      updatingHumans: store.updatingHumans,
      onDone: { store.send(.humanTapped($0)) },
      onDrop: { store.send(.humanDropped($0)) }
    )
    .task(id: drivesPolling) {
      guard drivesPolling else { return }
      await store.send(.task).finish()
    }
  }
}
