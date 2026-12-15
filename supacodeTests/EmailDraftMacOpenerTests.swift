import Foundation
import SupacodeUI
import Testing

@testable import supacode

/// Fork (email drafts): which Chrome profile a Claude panel draft opens in.
struct EmailDraftMacOpenerTests {
  let localState = Data(
    """
    {"profile":{"last_used":"Default","info_cache":{
      "Default":{"name":"work.example","user_name":"sam@work.example"},
      "Profile 2":{"name":"Personal","user_name":"me@gmail.com"},
      "Profile 3":{"name":"","user_name":""}}}}
    """.utf8)

  @Test func profilesCarryTheirNameAndSignedInAccount() {
    let profiles = EmailDraftMacOpener.profiles(localState: localState)
    #expect(profiles.map(\.directory) == ["Profile 2", "Profile 3", "Default"])
    #expect(profiles[2].account == "sam@work.example")
    #expect(profiles[1].name == "Profile 3")
    #expect(profiles[1].account == nil)
    #expect(EmailDraftMacOpener.profiles(localState: nil).isEmpty)
  }

  @Test func theProfileSignedInToTheAccountWinsUnlessAChoiceWasRemembered() {
    let profiles = EmailDraftMacOpener.profiles(localState: localState)
    let resolve = { (account: String?, remembered: String) in
      EmailDraftMacOpener.resolve(account: account, remembered: remembered, profiles: profiles)?.id
    }
    #expect(resolve("Sam@Work.Example", "") == "Default")
    #expect(resolve("sam@work.example", "Profile 2") == "Profile 2")
    #expect(resolve("sam@work.example", "default-browser") == "default-browser")
    // No match and nothing remembered: the row asks.
    #expect(resolve("other@example.com", "") == nil)
    // A remembered profile that no longer exists falls back to the match.
    #expect(resolve("me@gmail.com", "Profile 9") == "Profile 2")
    // Without Chrome there is nothing to pick: the default browser.
    #expect(EmailDraftMacOpener.resolve(account: "a@b.c", remembered: "", profiles: [])?.id == "default-browser")
  }

  @Test func targetsListEveryProfileThenTheDefaultBrowser() {
    let targets = EmailDraftMacOpener.targets(profiles: EmailDraftMacOpener.profiles(localState: localState))
    #expect(
      targets.map(\.title) == [
        "Chrome (Personal)", "Chrome (Profile 3)", "Chrome (work.example)", "Default Browser",
      ])
  }

  @Test func chromeGetsTheProfileThenTheURL() throws {
    let url = try #require(URL(string: "https://mail.google.com/mail/?authuser=a%40b.c#drafts"))
    #expect(
      EmailDraftMacOpener.chromeArguments(url: url, profile: "Profile 2")
        == ["--profile-directory=Profile 2", "https://mail.google.com/mail/?authuser=a%40b.c#drafts"])
    #expect(EmailDraftMacOpener.storageKey(account: "A@B.c") == "emailDraftOpenIn.a@b.c")
  }
}
