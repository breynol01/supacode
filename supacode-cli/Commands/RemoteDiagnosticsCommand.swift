import ArgumentParser
import Darwin
import Foundation

// Fork (remote companion): where the iOS app's diagnostics land, and a
// one-shot check of everything the phone needs from this Mac.

extension RemoteCommand {
  struct Diagnostics: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Store and list diagnostics sent by Supacode Remote.",
      discussion: """
        The iOS app uploads crash reports, MetricKit payloads and its connection \
        log after it connects. They are kept in ~/Library/Logs/SupacodeRemote/<device>/.
        """,
      subcommands: [Upload.self, List.self]
    )

    struct Upload: ParsableCommand {
      static let configuration = CommandConfiguration(
        abstract: "Write one base64 chunk of a diagnostics file (used by the iOS app).")

      @Option(name: .long, help: "Device folder name.")
      var device: String

      @Option(name: .long, help: "File name inside the device folder.")
      var name: String

      @Option(name: .long, help: "Base64-encoded bytes.")
      var data: String

      @Flag(name: .long, help: "Append to the file instead of replacing it.")
      var append = false

      func validate() throws {
        guard RemoteDiagnosticsStore.isSafeComponent(device), RemoteDiagnosticsStore.isSafeComponent(name) else {
          throw ValidationError("--device and --name may use letters, digits, '.', '_' and '-' only.")
        }
        guard Data(base64Encoded: data) != nil else {
          throw ValidationError("--data must be base64.")
        }
      }

      func run() throws {
        let url = try RemoteDiagnosticsStore().write(
          Data(base64Encoded: data) ?? Data(), device: device, name: name, append: append)
        print(url.path)
      }
    }

    struct List: ParsableCommand {
      static let configuration = CommandConfiguration(abstract: "List received diagnostics, newest first.")

      func run() throws {
        let files = RemoteDiagnosticsStore().files()
        guard !files.isEmpty else {
          print("No diagnostics received yet (\(RemoteDiagnosticsStore().root.path)).")
          return
        }
        let formatter = ISO8601DateFormatter()
        for file in files {
          let size = file.size.formatted(.byteCount(style: .file))
          print("\(formatter.string(from: file.modified))  \(size)  \(file.url.path)")
        }
      }
    }
  }

  struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Check everything Supacode Remote needs from this Mac.",
      discussion: """
        Checks Remote Login, the permissions sshd insists on, the authorized device \
        keys, that the CLI reaches the running app, and the latest diagnostics each \
        phone sent. The iOS app's connection check runs this too.
        """
    )

    @Flag(name: .long, help: "Print the report as JSON.")
    var json = false

    func run() throws {
      let checks = RemoteDoctor().run()
      if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        FileHandle.standardOutput.write(try encoder.encode(["checks": checks]))
        FileHandle.standardOutput.write(Data("\n".utf8))
      } else {
        print(checks.map(\.text).joined(separator: "\n"))
      }
      // JSON callers (the iOS app) read the statuses; a failing exit code would
      // hide stdout behind the SSH command error.
      if !json, checks.contains(where: { $0.status == "fail" }) { throw ExitCode(1) }
    }
  }
}

/// `~/Library/Logs/SupacodeRemote`, overridable with `SUPACODE_REMOTE_LOGS_DIR`.
nonisolated struct RemoteDiagnosticsStore {
  struct File {
    var url: URL
    var modified: Date
    var size: Int
  }

  let root: URL

  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    if let override = environment["SUPACODE_REMOTE_LOGS_DIR"], !override.isEmpty {
      root = URL(filePath: override, directoryHint: .isDirectory)
    } else {
      root = URL(filePath: RemoteDoctor.home(environment), directoryHint: .isDirectory)
        .appending(path: "Library/Logs/SupacodeRemote", directoryHint: .isDirectory)
    }
  }

  /// One path component: no separators, no `..`, nothing a shell would expand.
  static func isSafeComponent(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 128 && !value.hasPrefix(".")
      && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
  }

  func write(_ data: Data, device: String, name: String, append: Bool) throws -> URL {
    let directory = root.appending(path: device, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: name, directoryHint: .notDirectory)
    if append, let handle = try? FileHandle(forWritingTo: url) {
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: data)
    } else {
      try data.write(to: url, options: .atomic)
    }
    return url
  }

  func files() -> [File] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
    guard
      let enumerator = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
    else { return [] }
    var files: [File] = []
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
      files.append(File(url: url, modified: values.contentModificationDate ?? .distantPast, size: values.fileSize ?? 0))
    }
    return files.sorted { $0.modified > $1.modified }
  }
}

/// Mirrors `RemoteDoctorCheck` in SupacodeRemoteKit (the CLI doesn't link it).
nonisolated struct RemoteDoctorCheckOutput: Encodable, Equatable {
  var id: String
  var title: String
  var status: String
  var detail: String
  var hint: String

  var text: String {
    let mark = ["pass": "✓", "warn": "!", "fail": "✗"][status] ?? "–"
    return "\(mark) \(title): \(detail)" + (hint.isEmpty ? "" : "\n    → \(hint)")
  }
}

nonisolated struct RemoteDoctor {
  var environment = ProcessInfo.processInfo.environment
  /// Whether something accepts TCP connections on localhost:22.
  var sshListening: () -> Bool = { RemoteDoctor.isListening(port: 22) }
  /// Asks the running app for a snapshot; returns the error message on failure.
  var appReachable: () -> String? = {
    do {
      _ = try QueryDispatcher.rawQuery(resource: RemoteCommand.Query.snapshot, timeoutSeconds: 5)
      return nil
    } catch {
      // Fork (remote hardening): the same "did not answer" sentence the phone's
      // snapshot gets, not the enum's debug description (#103).
      return error.localizedDescription
    }
  }

  static func home(_ environment: [String: String]) -> String {
    environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
  }

  func run() -> [RemoteDoctorCheckOutput] {
    let home = Self.home(environment)
    let ssh = home + "/.ssh"
    let keysPath = ssh + "/authorized_keys"
    var checks: [RemoteDoctorCheckOutput] = []

    checks.append(
      sshListening()
        ? check("remote-login", "Remote Login", "pass", "sshd accepts connections on port 22.")
        : check(
          "remote-login", "Remote Login", "fail", "Nothing is listening on port 22.",
          "Turn on System Settings → General → Sharing → Remote Login."))

    checks.append(permissionCheck("home-permissions", "Home folder", path: home, maxMode: 0o755))
    checks.append(permissionCheck("ssh-permissions", "~/.ssh", path: ssh, maxMode: 0o700))

    let keys = try? String(contentsOfFile: keysPath, encoding: .utf8)
    if let keys {
      checks.append(permissionCheck("authorized-keys-permissions", "authorized_keys", path: keysPath, maxMode: 0o644))
      let devices = keys.split(whereSeparator: \.isNewline)
        .compactMap { line -> String? in
          let fields = line.split(separator: " ", maxSplits: 2)
          guard fields.count == 3, fields[2].hasPrefix("supacode-remote") else { return nil }
          return String(fields[2])
        }
      checks.append(
        devices.isEmpty
          ? check(
            "device-keys", "Device keys", "fail", "No supacode-remote key in authorized_keys.",
            "In the app: Settings → Copy Public Key, then append it to ~/.ssh/authorized_keys.")
          : check("device-keys", "Device keys", "pass", devices.joined(separator: ", ")))
    } else {
      checks.append(
        check(
          "device-keys", "Device keys", "fail", "~/.ssh/authorized_keys doesn't exist.",
          "In the app: Settings → Copy Public Key, then save it to ~/.ssh/authorized_keys (mode 600)."))
    }

    if let error = appReachable() {
      checks.append(
        check(
          "app", "Supacode app", "fail", error,
          "Open Supacode on this Mac. The phone talks to it through this CLI."))
    } else {
      checks.append(check("app", "Supacode app", "pass", "Running and answering the CLI."))
    }

    checks.append(diagnosticsCheck())
    return checks
  }

  private func check(
    _ id: String, _ title: String, _ status: String, _ detail: String, _ hint: String = ""
  ) -> RemoteDoctorCheckOutput {
    RemoteDoctorCheckOutput(id: id, title: title, status: status, detail: detail, hint: hint)
  }

  /// sshd's StrictModes ignores authorized_keys when these are writable by
  /// group or others, and the phone then only sees "authentication failed".
  private func permissionCheck(
    _ id: String, _ title: String, path: String, maxMode: mode_t
  ) -> RemoteDoctorCheckOutput {
    var info = stat()
    guard stat(path, &info) == 0 else {
      return check(id, title, "fail", "\(path) doesn't exist.")
    }
    let mode = info.st_mode & 0o777
    let octal = String(mode, radix: 8)
    guard mode & 0o022 == 0 else {
      return check(
        id, title, "fail", "\(path) is writable by others (mode \(octal)); sshd ignores the keys.",
        "chmod \(String(maxMode, radix: 8)) \(path)")
    }
    return check(id, title, "pass", "Mode \(octal).")
  }

  private func diagnosticsCheck() -> RemoteDoctorCheckOutput {
    let store = RemoteDiagnosticsStore(environment: environment)
    let files = store.files()
    guard let newest = files.first else {
      return check("phone-diagnostics", "Phone diagnostics", "pass", "None received yet.")
    }
    let crashes = files.filter { $0.url.lastPathComponent.hasPrefix("crash-") }
    let age = Date().timeIntervalSince(newest.modified)
    let detail =
      "\(files.count) file(s), newest \(newest.url.deletingLastPathComponent().lastPathComponent)/"
      + "\(newest.url.lastPathComponent) \(Int(age / 60)) min ago"
    guard !crashes.isEmpty else {
      return check("phone-diagnostics", "Phone diagnostics", "pass", detail)
    }
    return check(
      "phone-diagnostics", "Phone diagnostics", "warn", detail + "; \(crashes.count) crash report(s).",
      "supacode remote diagnostics list")
  }

  static func isListening(port: UInt16) -> Bool {
    let socketFD = socket(AF_INET, SOCK_STREAM, 0)
    guard socketFD >= 0 else { return false }
    defer { close(socketFD) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    return result == 0
  }
}
