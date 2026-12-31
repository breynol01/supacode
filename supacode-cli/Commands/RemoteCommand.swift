import ArgumentParser
import Darwin
import Foundation

/// Fork (remote companion): commands the Supacode Remote iOS app runs over SSH.
///
/// The wire shapes live in `SupacodeRemoteKit` (`RemoteProtocol`). The CLI
/// links that module only for the activity log (`LogsCommand`); the query and
/// parameter names below still mirror `RemoteProtocol.Query` / `.Param` by hand.
struct RemoteCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "remote",
    abstract: "Back end for the Supacode Remote iOS companion.",
    subcommands: [
      Snapshot.self,
      Attach.self,
      RegisterDevice.self,
      PushTest.self,
      Claude.self,
      ClaudeSurface.self,
      Input.self,
      View.self,
      Panel.self,
      Send.self,
      Outbox.self,
      Upload.self,
      Diagnostics.self,
      Doctor.self,
    ]
  )

  /// Mirrors `RemoteProtocol.Query`.
  enum Query {
    static let snapshot = "remoteSnapshot"
    static let attachInfo = "remoteAttachInfo"
    static let registerDevice = "remoteRegisterDevice"
    static let pushTest = "remotePushTest"
    static let attachmentSent = "remoteAttachmentSent"
  }

  /// Mirrors `RemoteProtocol.Param`.
  enum Param {
    static let surfaceID = "surfaceID"
    static let token = "token"
    static let environment = "environment"
    static let deviceName = "deviceName"
    static let kind = "kind"
    static let attachmentName = "attachmentName"
    static let attachmentMime = "attachmentMime"
    static let caption = "caption"
  }
}

extension RemoteCommand {
  struct Snapshot: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Print repositories, worktrees, tabs and agent status as JSON.")

    @OptionGroup var timeoutOption: TimeoutOption

    func run() throws {
      let data = try QueryDispatcher.rawQuery(resource: Query.snapshot, timeoutSeconds: timeoutOption.timeout)
      FileHandle.standardOutput.write(data)
      FileHandle.standardOutput.write(Data("\n".utf8))
    }
  }

  struct Attach: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Attach this terminal to the live session of a Supacode tab.",
      discussion: """
        Replaces this process with `zmx attach` on the surface's session, so the \
        terminal mirrors the pane shown in the app. Detach by closing the connection.
        """
    )

    @Option(name: .long, help: "Surface (content) UUID of the tab to attach to.")
    var surface: String

    @OptionGroup var timeoutOption: TimeoutOption

    func validate() throws {
      guard UUID(uuidString: surface) != nil else {
        throw ValidationError("--surface must be a UUID.")
      }
    }

    func run() throws {
      let data = try QueryDispatcher.rawQuery(
        resource: Query.attachInfo,
        params: [Param.surfaceID: surface],
        timeoutSeconds: timeoutOption.timeout
      )
      guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let zmxPath = info["zmxPath"] as? String,
        let zmxDir = info["zmxDir"] as? String,
        let sessionName = info["sessionName"] as? String
      else {
        throw SocketClient.Error.responseError("Malformed attach info from Supacode.")
      }
      setenv("ZMX_DIR", zmxDir, 1)
      // Never leave a stale app socket path in the attached shell's view.
      unsetenv("SUPACODE_SOCKET_PATH")
      let argv: [String] = [zmxPath, "attach", sessionName]
      var cArgs = argv.map { strdup($0) }
      cArgs.append(nil)
      execv(zmxPath, &cArgs)
      // Only reached when exec failed.
      let code = errno
      throw SocketClient.Error.responseError("Failed to exec zmx: \(String(cString: strerror(code)))")
    }
  }

  struct RegisterDevice: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "register-device",
      abstract: "Register an iOS device's APNs token for push notifications.")

    @Option(name: .long, help: "Hex APNs device token.")
    var token: String

    @Option(name: .long, help: "APNs environment: sandbox or production.")
    var environment: String = "production"

    @Option(name: .long, help: "Device name shown in Settings → Remote Access.")
    var name: String = "iOS device"

    /// Mirrors `RemotePushTarget`.
    @Option(name: .long, help: "What the token is for: alert or widget.")
    var kind: String = "alert"

    @OptionGroup var timeoutOption: TimeoutOption

    func validate() throws {
      guard ["alert", "widget"].contains(kind) else {
        throw ValidationError("--kind must be alert or widget.")
      }
      guard ["sandbox", "production"].contains(environment) else {
        throw ValidationError("--environment must be sandbox or production.")
      }
      guard !token.isEmpty, token.allSatisfy(\.isHexDigit) else {
        throw ValidationError("--token must be a hex APNs device token.")
      }
    }

    func run() throws {
      var params = [Param.token: token, Param.environment: environment, Param.deviceName: name]
      if kind != "alert" { params[Param.kind] = kind }
      try QueryDispatcher.commandQuery(
        resource: Query.registerDevice,
        params: params,
        timeoutSeconds: timeoutOption.timeout
      )
      print("registered")
    }
  }

  struct PushTest: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "push-test",
      abstract: "Send a test push to every registered device.")

    @OptionGroup var timeoutOption: TimeoutOption

    func run() throws {
      let delivered = try QueryDispatcher.commandQuery(
        resource: Query.pushTest,
        timeoutSeconds: timeoutOption.timeout
      )
      print("delivered to \(delivered ?? "0") device(s)")
    }
  }
}
