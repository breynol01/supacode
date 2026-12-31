import ComposableArchitecture
import SwiftUI

struct NewWorktreeView: View {
  @Bindable var store: StoreOf<NewWorktreeFeature>
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Branch name (blank for a random name)", text: $store.branch)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.body.monospaced())
          TextField("Base ref (blank for the default)", text: $store.base)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.body.monospaced())
        } footer: {
          Text("Created on the Mac in \(store.repositoryName) with the same rules as the Mac's New Worktree.")
        }
        Section {
          Toggle("Fetch origin first", isOn: $store.fetch)
          Toggle("Pin", isOn: $store.pin)
        }
        if let error = store.errorMessage {
          Section {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          }
        }
      }
      .navigationTitle("New Worktree")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          if store.isSubmitting {
            ProgressView()
          } else {
            Button("Create") { store.send(.submitTapped) }
              .help("Create the worktree on the Mac")
          }
        }
      }
      .interactiveDismissDisabled(store.isSubmitting)
    }
  }
}
