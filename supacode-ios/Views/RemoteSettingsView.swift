import ComposableArchitecture
import SwiftUI

struct RemoteSettingsView: View {
  @Bindable var store: StoreOf<RemoteSettingsFeature>
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Mac address", text: $store.draft.hostname, prompt: Text("macbook.tailnet-name.ts.net"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
          TextField("Home Wi-Fi address", text: $store.draft.fallbackHostname, prompt: Text("Optional: your-mac.local"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
          TextField("User name", text: $store.draft.username, prompt: Text("Your macOS short user name"))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          TextField("Port", value: $store.draft.port, format: .number.grouping(.never))
            .keyboardType(.numberPad)
          TextField("Supacode CLI path", text: $store.draft.cliPath, axis: .vertical)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.footnote.monospaced())
        } header: {
          Text("Mac")
        } footer: {
          Text(
            "Use the Mac's Tailscale name to reach it from anywhere. The home Wi-Fi address (the Mac's .local name) is tried when that can't be reached, so home works with Tailscale off. The CLI path is shown in Supacode → Settings → Remote Access."
          )
        }

        Section {
          if let publicKey = store.publicKey {
            Text(publicKey)
              .font(.caption.monospaced())
              .textSelection(.enabled)
            ShareLink(item: publicKey) { Label("Share Public Key", systemImage: "square.and.arrow.up") }
            Button("Copy Public Key", systemImage: "doc.on.doc") { UIPasteboard.general.string = publicKey }
          } else {
            ProgressView()
          }
          if let kind = store.keyKind {
            LabeledContent("Stored in", value: kind)
          }
        } header: {
          Text("This Device's SSH Key")
        } footer: {
          Text("Append this line to ~/.ssh/authorized_keys on the Mac. The private key never leaves this device.")
        }

        Section("Security") {
          LabeledContent("Pinned host key") {
            Text(store.pinnedFingerprint ?? "Not pinned yet")
              .font(.caption2.monospaced())
              .multilineTextAlignment(.trailing)
          }
          Button("Forget Pinned Host Key", role: .destructive) { store.send(.forgetHostKeyTapped) }
            .disabled(store.pinnedFingerprint == nil)
          Button("Create a New Device Key", role: .destructive) { store.send(.resetIdentityTapped) }
        }

        Section {
          Button("Test Connection", systemImage: "bolt.horizontal") { store.send(.testConnectionTapped) }
            .disabled(!store.draft.isComplete || store.isWorking)
          Button("Send Test Push", systemImage: "bell.badge") { store.send(.testPushTapped) }
            .disabled(!store.savedHost.isComplete || store.isWorking)
          if store.isWorking { ProgressView() }
          if let status = store.status {
            switch status {
            case .success(let message):
              Label(message, systemImage: "checkmark.circle").foregroundStyle(.green)
            case .failure(let message):
              Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
          }
        } footer: {
          Text("Pushes need an APNs key configured in Supacode → Settings → Remote Access on the Mac.")
        }
      }
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { store.send(.saveTapped) }
            .disabled(!store.draft.isComplete || store.draft == store.savedHost)
        }
      }
      .task { await store.send(.task).finish() }
    }
  }
}
