import Foundation
import Testing

@testable import supacode

@MainActor
struct PaneWindowManagerTests {
  @Test func reconcileWithoutALayoutOrWindowsIsTheDetachRace() {
    #expect(PaneWindowManager.missingLayoutOutcome(openWindowCount: 0) == .detached)
  }

  @Test func reconcileWithoutALayoutButWithWindowsIsALeak() {
    #expect(PaneWindowManager.missingLayoutOutcome(openWindowCount: 2) == .leakedWindows(count: 2))
  }

  @Test func reconcileAfterDetachLeavesTheManagerUsable() {
    let manager = PaneWindowManager()
    let worktreeID = Worktree.ID("/tmp/detached wt")
    manager.reconcile(worktreeID: worktreeID)
    manager.closeAll(for: worktreeID)
    manager.reconcile(worktreeID: worktreeID)
  }
}
