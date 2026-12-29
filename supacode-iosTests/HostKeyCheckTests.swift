import Testing

@testable import SupacodeRemote

/// Fork (remote widget): the app pins a Mac on first contact; the widget never does.
struct HostKeyCheckTests {
  private static func check(_ presented: String, _ pinned: String?, pinsNewHosts: Bool) throws {
    try PinningHostKeyValidator.check(presented: presented, pinned: pinned, pinsNewHosts: pinsNewHosts)
  }

  @Test func onlyTheAppTrustsANewMac() throws {
    try Self.check("ssh-ed25519 QUFB", nil, pinsNewHosts: true)
    #expect(throws: HostKeyNotPinned.self) {
      try Self.check("ssh-ed25519 QUFB", nil, pinsNewHosts: false)
    }
  }

  @Test(arguments: [true, false])
  func aPinnedMacMustPresentItsKey(_ pinsNewHosts: Bool) throws {
    try Self.check("ssh-ed25519 QUFB", "ssh-ed25519 QUFB", pinsNewHosts: pinsNewHosts)
    #expect(throws: HostKeyMismatch.self) {
      try Self.check("ssh-ed25519 QkJC", "ssh-ed25519 QUFB", pinsNewHosts: pinsNewHosts)
    }
  }
}
