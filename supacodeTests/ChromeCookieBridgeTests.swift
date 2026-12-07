import CommonCrypto
import CryptoKit
import Foundation
import Testing

@testable import supacode

struct ChromeCookieBridgeTests {
  @Test func hostKeysCoverHostAndParentDomains() {
    #expect(
      ChromeCookieStore.hostKeys(for: "Accounts.Example.com")
        == ["accounts.example.com", ".accounts.example.com", "example.com", ".example.com"])
    #expect(ChromeCookieStore.hostKeys(for: "localhost") == ["localhost", ".localhost"])
  }

  private static let localState = Data(
    """
    {"profile": {"last_used": "Profile 1", "info_cache": {
      "Default": {"name": "Personal"},
      "Profile 1": {"name": "Work"},
      "Profile 3": {"name": ""},
      "Profile 2": {"name": "alpha"}
    }}}
    """.utf8)

  @Test func profilesComeFromLocalStateSortedByName() {
    #expect(
      ChromeCookieStore.profiles(localState: Self.localState) == [
        .init(directory: "Profile 2", name: "alpha"),
        .init(directory: "Default", name: "Personal"),
        .init(directory: "Profile 3", name: "Profile 3"),
        .init(directory: "Profile 1", name: "Work"),
      ])
    #expect(ChromeCookieStore.profiles(localState: nil).isEmpty)
    #expect(ChromeCookieStore.profiles(localState: Data("not json".utf8)).isEmpty)
  }

  @Test func lastUsedProfileFallsBackToDefault() {
    #expect(ChromeCookieStore.lastUsedProfile(localState: Self.localState) == "Profile 1")
    #expect(ChromeCookieStore.lastUsedProfile(localState: nil) == "Default")
    #expect(ChromeCookieStore.lastUsedProfile(localState: Data(#"{"profile": {}}"#.utf8)) == "Default")
  }

  @Test func rememberedProfileWinsWhileChromeStillHasIt() {
    let known = ["Default", "Profile 1"]
    #expect(
      BrowserToolbar.resolveChromeProfile(remembered: "Profile 1", known: known, lastUsed: "Default")
        == "Profile 1")
    // Deleted in Chrome: fall back to Chrome's last-used profile.
    #expect(
      BrowserToolbar.resolveChromeProfile(remembered: "Profile 9", known: known, lastUsed: "Default")
        == "Default")
    #expect(
      BrowserToolbar.resolveChromeProfile(remembered: "", known: known, lastUsed: "Profile 1")
        == "Profile 1")
    // Unreadable profile list: trust the remembered choice.
    #expect(
      BrowserToolbar.resolveChromeProfile(remembered: "Profile 1", known: [], lastUsed: "Default")
        == "Profile 1")
  }

  @Test func siteKeyIsTheLastTwoHostLabels() {
    #expect(BrowserPasskeyBridge.siteKey(for: URL(string: "https://App.HubSpot.com/x")) == "hubspot.com")
    #expect(BrowserPasskeyBridge.siteKey(for: URL(string: "https://github.com")) == "github.com")
    #expect(BrowserPasskeyBridge.siteKey(for: URL(string: "http://localhost:8080")) == "localhost")
    #expect(BrowserPasskeyBridge.siteKey(for: nil) == nil)
  }

  @Test func chromeTimeConvertsFrom1601Epoch() {
    // 2026-01-01T00:00:00Z
    let unix: Double = 1_767_225_600
    let chrome = Int64((unix + 11_644_473_600) * 1_000_000)
    #expect(ChromeCookieStore.date(fromChromeTime: chrome) == Date(timeIntervalSince1970: unix))
    #expect(ChromeCookieStore.date(fromChromeTime: 0) == nil)
  }

  @Test func decryptsV10ValuesAndDropsTheHostDigest() throws {
    let key = ChromeCookieStore.deriveKey(password: Data("peanuts".utf8))
    let digest = Data(SHA256.hash(data: Data(".github.com".utf8)))
    let plaintext = digest + Data("session-value".utf8)
    let ciphertext = try #require(
      ChromeCookieStore.aes128CBC(plaintext, key: key, operation: CCOperation(kCCEncrypt)))
    let encrypted = Data("v10".utf8) + ciphertext
    #expect(ChromeCookieStore.decrypt(encrypted, key: key, schemaVersion: 24) == "session-value")

    let legacy =
      Data("v10".utf8)
      + (try #require(
        ChromeCookieStore.aes128CBC(Data("old".utf8), key: key, operation: CCOperation(kCCEncrypt))))
    #expect(ChromeCookieStore.decrypt(legacy, key: key, schemaVersion: 23) == "old")
    #expect(ChromeCookieStore.decrypt(Data("v11xyz".utf8), key: key, schemaVersion: 24) == nil)
  }

  @Test func rowMapsToCookieAndSkipsExpired() throws {
    let now = Date(timeIntervalSince1970: 1_767_225_600)
    let future = Int64((now.timeIntervalSince1970 + 3600 + 11_644_473_600) * 1_000_000)
    let row = ChromeCookieStore.Row(
      hostKey: ".github.com", name: "user_session", value: "abc", path: "/",
      expiresUTC: future, hasExpires: true, isSecure: true, isHTTPOnly: true, sameSite: 1)
    let cookie = try #require(ChromeCookieStore.cookie(from: row, now: now))
    #expect(cookie.domain == ".github.com")
    #expect(cookie.isSecure)
    #expect(cookie.isHTTPOnly)
    #expect(cookie.sameSitePolicy == .sameSiteLax)

    var expired = row
    expired.expiresUTC = Int64((now.timeIntervalSince1970 - 60 + 11_644_473_600) * 1_000_000)
    #expect(ChromeCookieStore.cookie(from: expired, now: now) == nil)

    var session = row
    session.hasExpires = false
    #expect(ChromeCookieStore.cookie(from: session, now: now)?.isSessionOnly == true)
  }

  @Test func signedInOnceThePopupLeavesTheAuthFlow() throws {
    let start = try #require(URL(string: "https://github.com/login"))
    let check = { (text: String) in
      BrowserPasskeyBridge.looksSignedIn(start: start, current: URL(string: text)!)
    }
    #expect(check("https://github.com/"))
    #expect(check("https://github.com/breynol01"))
    #expect(!check("https://github.com/login"))
    #expect(!check("https://github.com/sessions/two-factor/webauthn"))
    #expect(!check("https://accounts.google.com/"))
  }

  @Test func sameSiteMatchesSharedParentDomain() {
    #expect(
      BrowserPasskeyBridge.isSameSite(
        URL(string: "https://login.example.com/x"), URL(string: "https://app.example.com/")))
    #expect(
      !BrowserPasskeyBridge.isSameSite(
        URL(string: "https://example.com"), URL(string: "https://other.com")))
    #expect(!BrowserPasskeyBridge.isSameSite(nil, URL(string: "https://other.com")))
  }

  @MainActor
  @Test func availabilityCheckRaisesTheBanner() throws {
    let toolbar = BrowserToolbar(contentID: ContentID())
    let url = try #require(URL(string: "https://github.com/"))
    toolbar.reportPasskey(.detect, at: url)
    #expect(toolbar.passkeyRequestURL == url)
  }

  /// Chrome writes cookies to disk in batches; the import must wait for a row
  /// written after the popup's signed-in page, or a full write-back period.
  @Test func settledNeedsAFreshRowOrAFullWriteBackPeriod() {
    let landed = Date(timeIntervalSince1970: 1_000)
    var row = ChromeCookieStore.Row(
      hostKey: "github.com", name: "user_session", value: "", path: "/", expiresUTC: 0,
      hasExpires: false, isSecure: true, isHTTPOnly: true, sameSite: 1, lastUpdateUTC: 100)
    let soon = landed.addingTimeInterval(5)
    #expect(!BrowserPasskeyBridge.isSettled([row], after: 200, landedAt: landed, now: soon))
    row.lastUpdateUTC = 200
    #expect(BrowserPasskeyBridge.isSettled([row], after: 200, landedAt: landed, now: soon))
    // An already signed-in profile writes nothing new; the period elapsing settles it.
    let later = landed.addingTimeInterval(BrowserPasskeyBridge.writeBackWindow)
    #expect(BrowserPasskeyBridge.isSettled([], after: 200, landedAt: landed, now: later))
  }

  @Test func redactedURLDropsQueryAndFragment() throws {
    let url = try #require(URL(string: "https://github.com/login/oauth?code=secret#frag"))
    #expect(BrowserPasskeyBridge.redacted(url) == "https://github.com/login/oauth")
  }

  @Test func signInPagesAreRecognizedByPath() throws {
    let check = { (text: String) in BrowserPasskeyBridge.isSignInPage(URL(string: text)!) }
    #expect(check("https://app.hubspot.com/login/?loginRedirectUrl=x"))
    #expect(check("https://github.com/login"))
    #expect(!check("https://app.hubspot.com/contacts/1234567/objects/0-136/views/all/list"))
  }

  /// HubSpot: the login page redirects back to the record list once Chrome's
  /// session applies; that list is "signed in" even with the login query.
  @Test func hubSpotRecordListCountsAsSignedIn() throws {
    let start = try #require(
      URL(
        string:
          "https://app.hubspot.com/login/?loginRedirectUrl=https%3A%2F%2Fapp.hubspot.com%2Fcontacts"
      ))
    let list = try #require(
      URL(string: "https://app.hubspot.com/contacts/1234567/objects/0-136/views/all/list"))
    #expect(BrowserPasskeyBridge.looksSignedIn(start: start, current: list))
  }

  @MainActor
  @Test func signInPageRaisesTheBanner() throws {
    let toolbar = BrowserToolbar(contentID: ContentID())
    let login = try #require(URL(string: "https://app.hubspot.com/login/"))
    toolbar.paneNavigated(to: login)
    #expect(toolbar.passkeyRequestURL == login)
  }
}
