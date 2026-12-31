import Dependencies
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit

/// Fork (shared Claude panel): the Mac runs the panel's CLI commands with its
/// own bundled CLI, the same lines the phone runs over SSH.
extension SidePanelClient: @retroactive DependencyKey {
  public static let liveValue = SidePanelClient(
    commands: { RemoteCommandBuilder(cliPath: SidePanelCLI.path) },
    run: { command in try await SidePanelCLI.run(command) }
  )
}

nonisolated enum SidePanelCLI {
  struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  /// The CLI inside this app bundle, so the panel matches the running build.
  static var path: String {
    Bundle.main.resourceURL?.appending(path: "bin/supacode").path ?? RemoteCommandBuilder.defaultCLIPath
  }

  /// Runs a `RemoteCommandBuilder` line (POSIX-quoted) with `/bin/sh`.
  static func run(_ command: String) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", command]
      let stdout = Pipe()
      let stderr = Pipe()
      process.standardOutput = stdout
      process.standardError = stderr
      process.standardInput = FileHandle.nullDevice
      process.terminationHandler = { process in
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = stderr.fileHandleForReading.readDataToEndOfFile()
        if process.terminationStatus == 0 {
          continuation.resume(
            returning: (String(bytes: out, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
          let message = (String(bytes: err, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          continuation.resume(throwing: Failure(message: message.isEmpty ? "The Supacode CLI failed." : message))
        }
      }
      do {
        try process.run()
      } catch {
        continuation.resume(throwing: error)
      }
    }
  }
}
