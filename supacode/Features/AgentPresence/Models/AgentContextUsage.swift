import Foundation
import SupacodeSettingsShared

/// How much of an agent's context window a session on one surface has used, as
/// reported by the agent's status line (`AgentPresenceOSC.emitContextShell`).
/// `usedPercent` is nil when the agent has no figure yet (a fresh or cleared
/// session), which clears the dial.
nonisolated struct AgentContextUsage: Equatable, Sendable {
  let agent: SkillAgent
  let surfaceID: UUID
  let usedPercent: Int?
}
