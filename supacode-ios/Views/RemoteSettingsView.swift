import ComposableArchitecture
import SupacodeRemoteKit
import SwiftUI

struct RemoteSettingsView: View {
  @Bindable var store: StoreOf<RemoteSettingsFeature>
  @Environment(\.dismiss) private var dismiss
  // Fork (quick worktree): phone preferences, saved as they change.
  @Shared(.quickWorktreeEnabled) private var quickWorktreeEnabled
  @Shared(.quickWorktreeStartCommand) private var quickWorktreeStartCommand
  // Fork (email drafts): where the Claude panel opens a draft.
  @Shared(.emailDraftOpenIn) private var emailDraftOpenIn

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
          Toggle("Quick create on +", isOn: Binding($quickWorktreeEnabled))
            .accessibilityIdentifier("quick-worktree-toggle")
          TextField(
            "Start command", text: Binding($quickWorktreeStartCommand),
            prompt: Text("Blank opens a shell"), axis: .vertical
          )
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .font(.footnote.monospaced())
          .disabled(!quickWorktreeEnabled)
          .accessibilityIdentifier("quick-worktree-start-command")
          if quickWorktreeStartCommand != QuickWorktreeSettings.defaultStartCommand {
            Button("Use Claude in plan mode", systemImage: "arrow.uturn.backward") {
              $quickWorktreeStartCommand.withLock { $0 = QuickWorktreeSettings.defaultStartCommand }
            }
            .disabled(!quickWorktreeEnabled)
          }
        } header: {
          Text("New Worktree")
        } footer: {
          Text(
            "With quick create on, + makes a randomly named worktree, runs the start command in it after the repository's setup script, and opens it. Press and hold + for the full New Worktree sheet."
          )
        }

        Section {
          Picker("Open drafts in", selection: Binding($emailDraftOpenIn)) {
            ForEach(EmailDraftOpenTarget.allCases) { target in
              Label(target.title, systemImage: target.systemImage).tag(target.rawValue)
            }
          }
          .accessibilityIdentifier("email-draft-open-in")
        } header: {
          Text("Email Drafts")
        } footer: {
          Text(
            "Where a draft in the Claude panel opens. On iPhone, Gmail can't open one draft: Safari and the in-app browser open your Drafts folder, newest on top; the Gmail app opens its inbox. Press and hold a draft to pick another place; the pick is kept."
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

        DiagnosticsSection(store: store)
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

/// Connection check, sending reports to the Mac, and a deliberate test crash.
private struct DiagnosticsSection: View {
  @Bindable var store: StoreOf<RemoteSettingsFeature>

  var body: some View {
    Section {
      Button("Check Connection", systemImage: "stethoscope") { store.send(.runDoctorTapped) }
        .disabled(store.isDoctorRunning)
      ForEach(store.doctorChecks) { check in
        DoctorCheckRow(check: check)
      }
      if store.isDoctorRunning { ProgressView() }
      if !store.doctorChecks.isEmpty, !store.isDoctorRunning {
        Button("Copy Report", systemImage: "doc.on.doc") { UIPasteboard.general.string = store.doctorReport }
      }
      Button("Send Diagnostics to Mac", systemImage: "arrow.up.doc") { store.send(.sendDiagnosticsTapped) }
        .disabled(!store.savedHost.isComplete)
      if let status = store.diagnosticsStatus {
        Text(status).font(.footnote).foregroundStyle(.secondary)
      }
      DisclosureGroup("Developer") {
        LabeledContent("Build", value: DiagnosticsStore.buildDescription)
        Button("Crash Now (test crash reports)", role: .destructive) {
          DiagnosticsStore.log("developer", "test crash requested")
          DiagnosticsStore.flush()
          fatalError("Test crash from Settings → Diagnostics")
        }
      }
    } header: {
      Text("Diagnostics")
    } footer: {
      Text(
        "Crash reports and the connection log go to the Mac automatically after each connection. On the Mac: supacode remote doctor, supacode remote diagnostics list."
      )
    }
  }
}

private struct DoctorCheckRow: View {
  let check: RemoteDoctorCheck

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Label {
        Text(check.title).font(.subheadline.weight(.medium))
      } icon: {
        Image(systemName: symbol).foregroundStyle(color)
      }
      Text(check.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
      if !check.hint.isEmpty {
        Text(check.hint).font(.caption).foregroundStyle(color)
      }
    }
    .accessibilityIdentifier("doctor-\(check.id)")
  }

  private var symbol: String {
    switch check.status {
    case .pass: "checkmark.circle.fill"
    case .warn: "exclamationmark.triangle.fill"
    case .fail: "xmark.octagon.fill"
    case .skip: "minus.circle"
    }
  }

  private var color: Color {
    switch check.status {
    case .pass: .green
    case .warn: .orange
    case .fail: .red
    case .skip: .secondary
    }
  }
}
