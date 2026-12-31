import Dependencies
import Sharing
import SupacodeFeatures
import SupacodeRemoteKit

/// Fork (shared Claude panel): the phone runs the panel's CLI commands on the
/// Mac over the existing SSH connection.
extension SidePanelClient: @retroactive DependencyKey {
  public static let liveValue = SidePanelClient(
    commands: {
      @Shared(.hostConfig) var host
      return host.commands
    },
    run: { command in
      @Dependency(\.remoteClient) var remoteClient
      @Shared(.hostConfig) var host
      return try await remoteClient.run(command, host)
    }
  )
}
