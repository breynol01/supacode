import ComposableArchitecture
import SupacodeWatchKit
import SwiftUI

/// One prompt with its real option labels and descriptions, a scrollable plan
/// preview, and a text field for "Other…" and plan feedback.
struct PromptDetailView: View {
  let store: StoreOf<WatchAppFeature>
  let promptID: String

  var body: some View {
    if let entry = store.prompts[id: promptID] {
      PromptDetailContent(entry: entry, isAnswering: store.answeringPromptID == promptID) { action in
        store.send(.answerTapped(promptID: promptID, action))
      }
    } else {
      ProgressView()
    }
  }
}
