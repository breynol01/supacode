@preconcurrency import Citadel
import ConcurrencyExtras
import Dependencies
import Foundation
import Network
import SupacodeRemoteKit
import UserNotifications

/// Runs the connection step by step and says which step failed, instead of a
/// spinner: settings, this device's key, each address's reachability, SSH
/// login, the Mac-side checks (`supacode remote doctor`), the app's snapshot,
/// and push.
nonisolated struct ConnectionDoctor: Sendable {
  var run: @Sendable (HostConfig) -> AsyncStream<RemoteDoctorCheck>
}

/// How push registration went, recorded by the app delegate.
nonisolated enum PushDiagnostics {
  static let lastResult = LockIsolated<String?>(nil)
}

extension ConnectionDoctor: DependencyKey {
  static let liveValue = ConnectionDoctor { config in
    AsyncStream { continuation in
      let task = Task {
        await LiveDoctor(config: config, emit: { continuation.yield($0) }).run()
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  static let testValue = ConnectionDoctor { _ in AsyncStream { $0.finish() } }
}

extension DependencyValues {
  var connectionDoctor: ConnectionDoctor {
    get { self[ConnectionDoctor.self] }
    set { self[ConnectionDoctor.self] = newValue }
  }
}

private nonisolated struct LiveDoctor {
  let config: HostConfig
  let emit: @Sendable (RemoteDoctorCheck) -> Void

  func run() async {
    defer { DiagnosticsStore.log("doctor", "finished") }
    guard config.isComplete else {
      emit(
        RemoteDoctorCheck(
          id: "settings", title: "Settings", status: .fail, detail: "The Mac address or user name is missing.",
          hint: "Fill in the Mac section above."))
      return
    }
    emit(
      RemoteDoctorCheck(
        id: "settings", title: "Settings", status: .pass,
        detail: "\(config.username)@\(config.candidateHosts.joined(separator: " or ")):\(config.port)"))

    do {
      let identity = try SSHIdentity.loadOrCreate()
      emit(
        RemoteDoctorCheck(
          id: "key", title: "Device key", status: .pass,
          detail: identity.kind == .secureEnclave ? "In the Secure Enclave." : "In the Keychain."))
    } catch {
      emit(
        RemoteDoctorCheck(
          id: "key", title: "Device key", status: .fail, detail: error.localizedDescription,
          hint: "Settings → Create a New Device Key, then add it on the Mac."))
      return
    }

    var anyReachable = false
    for host in config.candidateHosts {
      let check = await Self.reach(host: host, port: config.port)
      anyReachable = anyReachable || check.status == .pass
      emit(check)
    }
    guard anyReachable else {
      skip(["ssh", "mac", "snapshot"], because: "no address answered")
      await emitPush()
      return
    }

    let started = ContinuousClock.now
    do {
      await RemoteConnection.shared.disconnect()
      _ = try await RemoteConnection.shared.client(for: config)
      let via = await RemoteConnection.shared.connectedHost ?? "?"
      let elapsed = started.duration(to: .now).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
      emit(
        RemoteDoctorCheck(id: "ssh", title: "SSH login", status: .pass, detail: "Logged in via \(via) in \(elapsed)."))
    } catch {
      emit(Self.sshFailure(error))
      skip(["mac", "snapshot"], because: "SSH login failed")
      await emitPush()
      return
    }

    await emitMacChecks()

    do {
      let data = try await RemoteConnection.shared.run(config.commands.snapshot(), config: config)
      let snapshot = try RemoteCoding.decoder().decode(RemoteSnapshot.self, from: data)
      if snapshot.protocolVersion > RemoteProtocol.version {
        emit(
          RemoteDoctorCheck(
            id: "snapshot", title: "Supacode on the Mac", status: .fail,
            detail:
              "The Mac speaks remote protocol \(snapshot.protocolVersion); this app knows \(RemoteProtocol.version).",
            hint: "Update Supacode Remote from TestFlight."))
      } else {
        let worktrees = snapshot.repositories.reduce(0) { $0 + $1.worktrees.count }
        emit(
          RemoteDoctorCheck(
            id: "snapshot", title: "Supacode on the Mac", status: .pass,
            detail: "\(snapshot.hostName): \(snapshot.repositories.count) repositories, \(worktrees) worktrees."))
      }
    } catch {
      emit(
        RemoteDoctorCheck(
          id: "snapshot", title: "Supacode on the Mac", status: .fail, detail: error.localizedDescription,
          hint: "Open Supacode on the Mac; the phone reads it through the CLI."))
    }

    await emitPush()
  }

  private func skip(_ ids: [String], because reason: String) {
    let titles = ["ssh": "SSH login", "mac": "Mac checks", "snapshot": "Supacode on the Mac"]
    for id in ids {
      emit(RemoteDoctorCheck(id: id, title: titles[id] ?? id, status: .skip, detail: "Skipped: \(reason)."))
    }
  }

  /// The Mac's own report, prefixed so it reads as one list.
  private func emitMacChecks() async {
    do {
      let data = try await RemoteConnection.shared.run(config.commands.doctor(), config: config)
      let report = try JSONDecoder().decode(RemoteDoctorReport.self, from: data)
      for var check in report.checks {
        check.id = "mac-" + check.id
        check.title = "Mac: " + check.title
        emit(check)
      }
    } catch RemoteConnectionError.commandFailed(let exitCode, let message) where exitCode == 127 {
      emit(
        RemoteDoctorCheck(
          id: "mac", title: "Mac checks", status: .fail, detail: "No Supacode CLI at \(config.cliPath). \(message)",
          hint: "Copy the CLI path from Supacode → Settings → Remote Access into Settings here."))
    } catch {
      // An older Supacode without `remote doctor`: not fatal, the snapshot still tells.
      emit(
        RemoteDoctorCheck(
          id: "mac", title: "Mac checks", status: .warn, detail: error.localizedDescription,
          hint: "Update Supacode on the Mac for its side of the check."))
    }
  }

  private func emitPush() async {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    let registration = PushDiagnostics.lastResult.value ?? "No reply from iOS yet."
    switch settings.authorizationStatus {
    case .authorized, .provisional, .ephemeral:
      let failed = registration.hasPrefix("Failed")
      emit(
        RemoteDoctorCheck(
          id: "push", title: "Push", status: failed ? .warn : .pass, detail: registration,
          hint: failed ? "Push needs the aps-environment entitlement; TestFlight builds have it." : ""))
    case .denied:
      emit(
        RemoteDoctorCheck(
          id: "push", title: "Push", status: .warn, detail: "Notifications are off for Supacode Remote.",
          hint: "iOS Settings → Notifications → Supacode Remote."))
    default:
      emit(RemoteDoctorCheck(id: "push", title: "Push", status: .warn, detail: "Not asked yet. \(registration)"))
    }
  }

  static func sshFailure(_ error: any Error) -> RemoteDoctorCheck {
    switch error {
    case RemoteConnectionError.authenticationRejected:
      RemoteDoctorCheck(
        id: "ssh", title: "SSH login", status: .fail, detail: "The Mac refused this device's key.",
        hint:
          "Copy Public Key above and add it to ~/.ssh/authorized_keys on the Mac (run `supacode remote doctor` there).")
    case is HostKeyMismatch:
      RemoteDoctorCheck(
        id: "ssh", title: "SSH login", status: .fail, detail: "The Mac's host key changed since it was pinned.",
        hint: "If you reinstalled macOS or changed Macs, use Forget Pinned Host Key.")
    default:
      RemoteDoctorCheck(
        id: "ssh", title: "SSH login", status: .fail, detail: String(describing: error),
        hint: "Run `supacode remote doctor` on the Mac.")
    }
  }

  /// TCP connect with a 5 second limit. Separates "no route / DNS / refused"
  /// from SSH problems.
  static func reach(host: String, port: Int) async -> RemoteDoctorCheck {
    let id = "reach-\(host)"
    let title = "Reach \(host)"
    guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
      return RemoteDoctorCheck(id: id, title: title, status: .fail, detail: "Invalid port \(port).")
    }
    let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
    let started = ContinuousClock.now
    let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
      let resumed = LockIsolated(false)
      let finish: @Sendable (String?) -> Void = { result in
        let first = resumed.withValue { done in
          defer { done = true }
          return !done
        }
        guard first else { return }
        connection.cancel()
        continuation.resume(returning: result)
      }
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready: finish(nil)
        case .failed(let error): finish(error.localizedDescription)
        case .waiting(let error): finish(error.localizedDescription)
        default: break
        }
      }
      connection.start(queue: .global())
      DispatchQueue.global().asyncAfter(deadline: .now() + 5) { finish("No answer within 5 seconds.") }
    }
    let elapsed = started.duration(to: .now).formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
    DiagnosticsStore.log("doctor", "reach \(host):\(port) → \(outcome ?? "ok") in \(elapsed)")
    guard let outcome else {
      return RemoteDoctorCheck(id: id, title: title, status: .pass, detail: "Port \(port) answered in \(elapsed).")
    }
    let hint =
      host.hasSuffix(".local")
      ? "This address only works on the same Wi-Fi as the Mac."
      : "Is Tailscale on here and on the Mac, and is the Mac awake?"
    return RemoteDoctorCheck(id: id, title: title, status: .fail, detail: outcome, hint: hint)
  }
}
