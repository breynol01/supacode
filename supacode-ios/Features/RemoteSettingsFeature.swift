import ComposableArchitecture
import Foundation
import SupacodeRemoteKit

/// Host setup, this device's SSH public key, host key pin, and push test.
@Reducer
struct RemoteSettingsFeature {
  @ObservableState
  struct State: Equatable {
    @Shared(.hostConfig) var host
    var draft: HostConfig
    var publicKey: String?
    var keyKind: String?
    var pinnedFingerprint: String?
    var status: Status?
    var isWorking = false
    /// Connection check results, in the order they ran.
    var doctorChecks: [RemoteDoctorCheck] = []
    var isDoctorRunning = false
    var diagnosticsStatus: String?

    var doctorReport: String {
      "Supacode Remote \(DiagnosticsStore.buildDescription)\n" + RemoteDoctorReport.text(for: doctorChecks)
    }

    enum Status: Equatable {
      case success(String)
      case failure(String)
    }

    /// Read-only view of the saved host for views (see `RemoteAppFeature.State.hostConfig`).
    var savedHost: HostConfig { host }

    init() {
      @Shared(.hostConfig) var host
      draft = host
      pinnedFingerprint = Self.fingerprint(for: host)
    }

    /// The primary's pin, or the fallback's until the primary has one.
    static func fingerprint(for host: HostConfig) -> String? {
      host.candidateHosts.lazy
        .compactMap { HostKeyStore.pinnedKey(for: host.pinKey(for: $0)) }
        .first
        .map(HostKeyStore.fingerprint(of:))
    }
  }

  enum Action: BindableAction {
    case binding(BindingAction<State>)
    case task
    case identityLoaded(Result<IdentityInfo, any Error>)
    case saveTapped
    case testConnectionTapped
    case testPushTapped
    case forgetHostKeyTapped
    case resetIdentityTapped
    case connectionTested(Result<String, any Error>)
    case pushTested(Result<String, any Error>)
    case runDoctorTapped
    case doctorCheck(RemoteDoctorCheck)
    case doctorFinished
    case sendDiagnosticsTapped
    case diagnosticsSent(Int)
    case delegate(Delegate)

    @CasePathable
    enum Delegate: Equatable {
      case hostChanged
    }
  }

  struct IdentityInfo: Equatable, Sendable {
    var publicKey: String
    var kind: String
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.connectionDoctor) var connectionDoctor
  @Dependency(\.diagnosticsShipper) var diagnosticsShipper

  private enum CancelID { case doctor }

  var body: some ReducerOf<Self> {
    BindingReducer()
    Reduce { state, action in
      switch action {
      case .binding:
        return .none

      case .task:
        return loadIdentity()

      case .identityLoaded(.success(let info)):
        state.publicKey = info.publicKey
        state.keyKind = info.kind
        return .none

      case .identityLoaded(.failure(let error)):
        state.status = .failure("Couldn't create this device's SSH key: \(error.localizedDescription)")
        return .none

      case .saveTapped:
        let changed = state.draft != state.host
        state.$host.withLock { $0 = state.draft }
        state.pinnedFingerprint = State.fingerprint(for: state.draft)
        state.status = .success("Saved.")
        return changed ? .send(.delegate(.hostChanged)) : .none

      case .testConnectionTapped:
        state.$host.withLock { $0 = state.draft }
        state.isWorking = true
        state.status = nil
        let host = state.draft
        return .run { send in
          await send(
            .connectionTested(
              Result {
                let snapshot = try await remoteClient.snapshot(host)
                let worktrees = snapshot.repositories.reduce(0) { $0 + $1.worktrees.count }
                // With two addresses, say which one answered.
                let via =
                  host.candidateHosts.count > 1 ? await remoteClient.connectedHost().map { " via \($0)" } ?? "" : ""
                return
                  "Connected to \(snapshot.hostName)\(via): \(snapshot.repositories.count) repositories, \(worktrees) worktrees."
              }
            )
          )
        }

      case .testPushTapped:
        state.isWorking = true
        state.status = nil
        let host = state.host
        return .run { send in
          await send(.pushTested(Result { try await remoteClient.run(host.commands.pushTest(), host) }))
        }

      case .forgetHostKeyTapped:
        for host in state.draft.candidateHosts { HostKeyStore.forget(state.draft.pinKey(for: host)) }
        state.pinnedFingerprint = nil
        state.status = .success("Pinned host key forgotten. The next connection pins the Mac's current key.")
        return .run { _ in await remoteClient.disconnect() }

      case .resetIdentityTapped:
        SSHIdentity.reset()
        state.publicKey = nil
        state.status = .success("New key created. Replace the old one in ~/.ssh/authorized_keys on the Mac.")
        return .merge(.run { _ in await remoteClient.disconnect() }, loadIdentity())

      case .connectionTested(.success(let message)):
        state.isWorking = false
        state.pinnedFingerprint = State.fingerprint(for: state.draft)
        state.status = .success(message)
        return .send(.delegate(.hostChanged))

      case .pushTested(.success(let output)):
        state.isWorking = false
        state.status = .success(output.isEmpty ? "Test push sent." : "Test push \(output).")
        return .none

      case .connectionTested(.failure(let error)), .pushTested(.failure(let error)):
        state.isWorking = false
        state.status = .failure(error.localizedDescription)
        return .none

      case .runDoctorTapped:
        state.$host.withLock { $0 = state.draft }
        state.doctorChecks = []
        state.isDoctorRunning = true
        let host = state.draft
        DiagnosticsStore.log("doctor", "started")
        return .run { send in
          for await check in connectionDoctor.run(host) {
            await send(.doctorCheck(check))
          }
          await send(.doctorFinished)
        }
        .cancellable(id: CancelID.doctor, cancelInFlight: true)

      case .doctorCheck(let check):
        state.doctorChecks.append(check)
        if check.status == .fail || check.status == .warn {
          DiagnosticsStore.log("doctor", "\(check.status.rawValue) \(check.title): \(check.detail)")
        }
        return .none

      case .doctorFinished:
        state.isDoctorRunning = false
        state.pinnedFingerprint = State.fingerprint(for: state.draft)
        return .none

      case .sendDiagnosticsTapped:
        state.diagnosticsStatus = "Sending…"
        let host = state.host
        let report = state.doctorChecks.isEmpty ? nil : Data(state.doctorReport.utf8)
        return .run { [diagnosticsShipper, remoteClient] send in
          if let report {
            DiagnosticsStore.savePending(report, name: DiagnosticsStore.timestampedName("doctor", extension: "txt"))
          }
          let count = await diagnosticsShipper.ship(device: UIDeviceInfo.folderName, commands: host.commands) {
            _ = try await remoteClient.run($0, host)
          }
          await send(.diagnosticsSent(count))
        }

      case .diagnosticsSent(let count):
        state.diagnosticsStatus =
          count == 0
          ? "Nothing reached the Mac. Run the connection check."
          : "Sent \(count) file(s) to ~/Library/Logs/SupacodeRemote/\(UIDeviceInfo.folderName) on the Mac."
        return .none

      case .delegate:
        return .none
      }
    }
  }

  private func loadIdentity() -> Effect<Action> {
    .run { send in
      await send(
        .identityLoaded(
          Result {
            let identity = try SSHIdentity.loadOrCreate()
            return IdentityInfo(
              publicKey: identity.openSSHPublicKey,
              kind: identity.kind == .secureEnclave ? "Secure Enclave" : "Keychain (no Secure Enclave)"
            )
          }
        )
      )
    }
  }
}
