import AppKit
import Sharing
import SupacodeRemoteKit
import SupacodeSettingsShared
import SwiftUI
import UniformTypeIdentifiers

/// Fork (remote companion): Settings → Remote Access. Setup for the Supacode
/// Remote iOS app (SSH reachability, CLI path) and APNs push credentials.
/// Reads and writes `@Shared(.remoteSettings)` directly; the `.p8` key goes
/// to the Keychain through `RemotePushKeychain`.
struct RemoteSettingsView: View {
  @Shared(.remoteSettings) private var settings
  @State private var isImportingKey = false
  @State private var hasKey = RemotePushKeychain.hasKey()
  @State private var status: Status?
  @State private var isSendingTest = false

  private enum Status: Equatable {
    case success(String)
    case failure(String)
  }

  private var cliPath: String {
    Bundle.main.resourceURL?
      .appending(path: "bin/supacode", directoryHint: .notDirectory)
      .path(percentEncoded: false) ?? RemoteCommandBuilder.defaultCLIPath
  }

  var body: some View {
    Form {
      connectionSection
      pushCredentialsSection
      pushTriggersSection
      devicesSection
    }
    .formStyle(.grouped)
    .contentMargins(.trailing, 6, for: .scrollIndicators)
    .padding(.top, -20)
    .padding(.leading, -8)
    .padding(.trailing, -6)
    .navigationTitle("Remote Access")
    .fileImporter(
      isPresented: $isImportingKey,
      allowedContentTypes: [UTType(filenameExtension: "p8") ?? .data, .data],
      onCompletion: importKey
    )
  }

  // MARK: Sections.

  private var connectionSection: some View {
    Section {
      LabeledContent("Companion CLI path") {
        HStack {
          Text(cliPath)
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .lineLimit(1)
            .truncationMode(.middle)
          Button("Copy", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(cliPath, forType: .string)
          }
          .labelStyle(.iconOnly)
          .help("Copy the CLI path to paste into Supacode Remote's host settings")
        }
      }
      LabeledContent("Remote Login (SSH)") {
        Button("Open Sharing Settings…") {
          if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
            NSWorkspace.shared.open(url)
          }
        }
        .help("Turn on Remote Login so the companion can connect over SSH")
      }
    } header: {
      Text("Connection")
    } footer: {
      Text(
        """
        Supacode Remote connects to this Mac over SSH (we recommend Tailscale for reaching it from \
        anywhere) and drives the bundled CLI. Turn on Remote Login, add the companion's public key \
        to ~/.ssh/authorized_keys, and keep the Mac awake: a sleeping Mac can't be reached or send pushes. \
        Set Developer → "Allow dangerous actions" to include the CLI, or remote tab commands wait on a \
        confirmation dialog on this Mac.
        """
      )
    }
  }

  private var pushCredentialsSection: some View {
    Section {
      Toggle("Send push notifications", isOn: Binding($settings).pushEnabled)
      TextField("Team ID", text: Binding($settings).teamID, prompt: Text("10-character Team ID"))
        .font(.body.monospaced())
      TextField("Key ID", text: Binding($settings).keyID, prompt: Text("10-character APNs key ID"))
        .font(.body.monospaced())
      TextField("Companion bundle ID", text: Binding($settings).topic, prompt: Text("Bundle ID of Supacode Remote"))
        .font(.body.monospaced())
      LabeledContent("APNs auth key (.p8)") {
        HStack {
          Text(hasKey ? "Stored in Keychain" : "Not set")
            .foregroundStyle(hasKey ? .primary : .secondary)
          Button(hasKey ? "Replace…" : "Import…") { isImportingKey = true }
            .help("Import the .p8 APNs auth key downloaded from your Apple Developer account")
          if hasKey {
            Button("Remove", role: .destructive) {
              RemotePushKeychain.delete()
              hasKey = false
            }
            .help("Delete the APNs key from the Keychain")
          }
        }
      }
      HStack {
        Button("Send Test Push") { sendTest() }
          .disabled(isSendingTest || settings.devices.isEmpty)
          .help("Send a test notification to every registered device")
        if isSendingTest { ProgressView().controlSize(.small) }
        if let status {
          switch status {
          case .success(let message):
            Label(message, systemImage: "checkmark.circle").foregroundStyle(.green)
          case .failure(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          }
        }
      }
    } header: {
      Text("Push Notifications")
    } footer: {
      Text(
        """
        Pushes go straight from this Mac to Apple's push service using a token-based APNs key \
        (Certificates, Identifiers & Profiles → Keys). The key stays in your login Keychain.
        """
      )
    }
  }

  private var pushTriggersSection: some View {
    Section("Notify Me When") {
      Toggle("An agent is waiting for input", isOn: Binding($settings).pushOnAwaitingInput)
      Toggle("An agent finishes its turn", isOn: Binding($settings).pushOnFinished)
      Toggle("An agent errors", isOn: Binding($settings).pushOnError)
      Toggle("A terminal posts a notification", isOn: Binding($settings).pushOnTerminalNotifications)
      Toggle(isOn: Binding($settings).onlyWhenAway) {
        Text("Only when I'm away from this Mac")
        Text("Screen locked, or no keyboard or mouse input for the delay below.")
      }
      Stepper(
        "Away after \(settings.awayAfterMinutes) min",
        value: Binding($settings).awayAfterMinutes,
        in: 0...60
      )
      .disabled(!settings.onlyWhenAway)
      Toggle(isOn: Binding($settings).actionablePush) {
        Text("Actionable notifications")
        Text("Show the agent's question or plan, with buttons to answer from the iPhone or Apple Watch.")
      }
    }
    .disabled(!settings.pushEnabled)
  }

  private var devicesSection: some View {
    Section {
      if settings.devices.isEmpty {
        Text("No devices yet. Open Supacode Remote and connect to this Mac to register.")
          .foregroundStyle(.secondary)
      }
      ForEach(settings.devices) { device in
        LabeledContent {
          Button("Remove", role: .destructive) {
            $settings.withLock { $0.removeDevice(token: device.token) }
          }
          .help("Stop sending pushes to this device")
        } label: {
          Text(device.name)
          let registered = device.registeredAt.formatted(.relative(presentation: .named))
          Text("\(device.environment.rawValue) · registered \(registered)")
        }
      }
    } header: {
      Text("Registered Devices")
    }
  }

  // MARK: Actions.

  private func importKey(_ result: Result<URL, any Error>) {
    switch result {
    case .failure(let error):
      status = .failure(error.localizedDescription)
    case .success(let url):
      let accessed = url.startAccessingSecurityScopedResource()
      defer { if accessed { url.stopAccessingSecurityScopedResource() } }
      guard let pem = try? String(contentsOf: url, encoding: .utf8), APNsRequestBuilder.isValidKey(pem: pem) else {
        status = .failure("That file isn't a valid .p8 APNs key.")
        return
      }
      do {
        try RemotePushKeychain.save(pem: pem)
        hasKey = true
        // Apple names the file AuthKey_<KEYID>.p8; prefill the Key ID from it.
        let stem = url.deletingPathExtension().lastPathComponent
        if stem.hasPrefix("AuthKey_"), settings.keyID.isEmpty {
          $settings.withLock { $0.keyID = String(stem.dropFirst("AuthKey_".count)) }
        }
        status = .success("Key saved to Keychain.")
      } catch {
        status = .failure("Couldn't save the key to the Keychain.")
      }
    }
  }

  private func sendTest() {
    isSendingTest = true
    status = nil
    Task {
      let result = await RemotePushClient.liveValue.sendTest()
      isSendingTest = false
      switch result {
      case .success(let count): status = .success("Delivered to \(count) device(s).")
      case .failure(let error): status = .failure(error.message)
      }
    }
  }
}
