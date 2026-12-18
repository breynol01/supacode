import Dependencies
import Foundation
import SupacodeRemoteKit

/// Fork (shared Claude panel): how an app runs the Supacode CLI command lines
/// `SidePanelFeature` builds. This target declares the interface only; each
/// app registers its own `liveValue` (`extension SidePanelClient: DependencyKey`):
/// the Mac runs its bundled CLI locally, the phone runs it on the Mac over SSH.
public struct SidePanelClient: Sendable {
  /// The builder for the CLI the commands run against.
  public var commands: @Sendable () -> RemoteCommandBuilder
  /// Runs a command line and returns its stdout, trimmed.
  public var run: @Sendable (_ command: String) async throws -> String

  public init(
    commands: @escaping @Sendable () -> RemoteCommandBuilder,
    run: @escaping @Sendable (_ command: String) async throws -> String
  ) {
    self.commands = commands
    self.run = run
  }
}

extension SidePanelClient: TestDependencyKey {
  public static let testValue = SidePanelClient(
    commands: { RemoteCommandBuilder(cliPath: "supacode") },
    run: unimplemented("SidePanelClient.run", placeholder: "")
  )

  public static let previewValue = SidePanelClient(
    commands: { RemoteCommandBuilder(cliPath: "supacode") },
    run: { _ in "" }
  )
}

extension DependencyValues {
  public var sidePanelClient: SidePanelClient {
    get { self[SidePanelClient.self] }
    set { self[SidePanelClient.self] = newValue }
  }
}
