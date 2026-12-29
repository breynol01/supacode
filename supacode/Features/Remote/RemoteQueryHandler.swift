import ComposableArchitecture
import Foundation
import IdentifiedCollections
import Sharing
import SupacodeRemoteKit
import SupacodeSettingsShared
import SystemConfiguration

/// Socket queries that serve the Supacode Remote iOS companion. The companion
/// reaches them over SSH through `supacode remote …`; see `ARCHITECTURE.md`.
///
/// Queries read state directly instead of going through the reducer, matching
/// the existing `handleQuery` resources.
@MainActor
enum RemoteQueryHandler {
  private static let logger = SupaLogger("RemoteQuery")

  /// The Mac's user-facing Computer Name. `SCDynamicStore` is a
  /// local lookup; `Host.current()` can block on DNS, so it is avoided here.
  static let computerName: String =
    (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"

  static func handles(_ resource: String) -> Bool {
    switch resource {
    case RemoteProtocol.Query.snapshot,
      RemoteProtocol.Query.attachInfo,
      RemoteProtocol.Query.registerDevice,
      RemoteProtocol.Query.pushTest,
      RemoteProtocol.Query.attachmentSent:
      true
    default:
      false
    }
  }

  static func handle(
    resource: String,
    params: [String: String],
    clientFD: Int32,
    terminalManager: WorktreeTerminalManager,
    store: StoreOf<AppFeature>
  ) {
    switch resource {
    case RemoteProtocol.Query.snapshot:
      @Shared(.appStorage("worktreeRowHideSubtitleOnMatch")) var hideSubtitleOnMatch = true
      let snapshot = RemoteSnapshotBuilder.build(
        repositories: store.repositories,
        presence: store.agentPresence,
        layout: { terminalManager.layoutState(for: $0)?.layout },
        hostName: computerName,
        now: Date(),
        hideSubtitleOnMatch: hideSubtitleOnMatch,
        views: RemoteViewRegistry.load(),
        since: RemoteActivityClock.sharedSince
      )
      RemoteSnapshotCache.store(snapshot)  // Fork (remote hardening)
      reply(clientFD: clientFD, encoding: snapshot)

    case RemoteProtocol.Query.attachInfo:
      guard let raw = params[RemoteProtocol.Param.surfaceID], let surfaceID = UUID(uuidString: raw) else {
        fail(clientFD, "Missing or invalid surfaceID.")
        return
      }
      // `zmx attach` creates a session when none exists, so refuse surfaces the
      // Mac no longer shows rather than spawning a stray shell.
      guard isLiveSurface(surfaceID, repositories: store.repositories, terminalManager: terminalManager) else {
        fail(clientFD, "That terminal is no longer open on the Mac.")
        return
      }
      guard let zmxURL = ZmxClient.liveValue.executableURL() else {
        fail(clientFD, "zmx is not bundled with this build; terminal attach is unavailable.")
        return
      }
      let info = RemoteAttachInfo(
        zmxPath: zmxURL.path(percentEncoded: false),
        zmxDir: ZmxSocketBudget.socketDir(),
        sessionName: ZmxSessionID.make(surfaceID: surfaceID)
      )
      reply(clientFD: clientFD, encoding: info)

    case RemoteProtocol.Query.registerDevice:
      guard let token = params[RemoteProtocol.Param.token]?.lowercased(),
        RemoteDevice.isValidToken(token)
      else {
        fail(clientFD, "Missing or invalid APNs device token.")
        return
      }
      let environment =
        params[RemoteProtocol.Param.environment].flatMap(RemotePushEnvironment.init(rawValue:)) ?? .production
      let name = params[RemoteProtocol.Param.deviceName].flatMap { $0.isEmpty ? nil : $0 } ?? "iOS device"
      let target = params[RemoteProtocol.Param.kind].flatMap(RemotePushTarget.init(rawValue:)) ?? .alert
      @Shared(.remoteSettings) var remoteSettings
      $remoteSettings.withLock {
        $0.register(
          RemoteDevice(token: token, environment: environment, name: name, registeredAt: Date()), for: target)
      }
      logger.info("Registered remote device \(name) (\(environment.rawValue), \(target.rawValue)).")
      AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: true)

    case RemoteProtocol.Query.pushTest:
      Task {
        let result = await RemotePushClient.liveValue.sendTest()
        switch result {
        case .success(let delivered):
          AgentHookSocketServer.sendCommandResponse(
            clientFD: clientFD, ok: true, resourceID: "\(delivered)")
        case .failure(let error):
          AgentHookSocketServer.sendCommandResponse(
            clientFD: clientFD, ok: false, error: error.message)
        }
      }

    case RemoteProtocol.Query.attachmentSent:
      guard let raw = params[RemoteProtocol.Param.surfaceID], let surfaceID = UUID(uuidString: raw) else {
        fail(clientFD, "Missing or invalid surfaceID.")
        return
      }
      let sent = attachmentSent(surfaceID: surfaceID, params: params, store: store)
      AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: true)
      Task { await RemotePushClient.liveValue.attachmentSent(sent) }

    default:
      fail(clientFD, "Unknown resource: \(resource)")
    }
  }

  /// Fork (remote send): the push for a sent file, named after the tab's agent
  /// and worktree.
  static func attachmentSent(
    surfaceID: UUID,
    params: [String: String],
    store: StoreOf<AppFeature>
  ) -> RemotePushClient.AttachmentSent {
    let worktreeID = store.repositories.surfaceToItemID[surfaceID]
    let agent = store.agentPresence.agents(across: [surfaceID], badgesEnabled: true).first?.agent
    return RemotePushClient.AttachmentSent(
      surfaceID: surfaceID,
      name: params[RemoteProtocol.Param.attachmentName] ?? "file",
      mime: params[RemoteProtocol.Param.attachmentMime] ?? "",
      caption: params[RemoteProtocol.Param.caption].flatMap { $0.isEmpty ? nil : $0 },
      agentName: agent?.displayName,
      worktreeID: worktreeID.map { WorktreeStatusQueryResponse.encoded(id: $0.rawValue) },
      worktreeName: store.repositories.worktree(for: worktreeID)?.name
    )
  }

  private static func isLiveSurface(
    _ surfaceID: UUID,
    repositories: RepositoriesFeature.State,
    terminalManager: WorktreeTerminalManager
  ) -> Bool {
    repositories.repositories.contains { repository in
      repository.worktrees.contains { worktree in
        terminalManager.layoutState(for: worktree.id)?.layout.panes.contains { pane in
          pane.tabs.contains { $0.content.id.rawValue == surfaceID && $0.content.kind == .terminal }
        } ?? false
      }
    }
  }

  private static func reply(clientFD: Int32, encoding value: some Encodable) {
    do {
      let data = try RemoteCoding.encoder().encode(value)
      AgentHookSocketServer.sendJSONResponse(clientFD: clientFD, payload: data)
    } catch {
      fail(clientFD, "Failed to encode remote response.")
    }
  }

  private static func fail(_ clientFD: Int32, _ message: String) {
    AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: false, error: message)
  }
}
