import Foundation
import Testing
import WebKit

@testable import supacode

struct BrowserUserAgentTests {
  @Test func applicationNameUsesSafariMajorVersion() {
    #expect(
      BrowserUserAgent.applicationName(safariVersion: "18.3.1") == "Version/18.0 Safari/605.1.15")
    #expect(BrowserUserAgent.applicationName(safariVersion: "26") == "Version/26.0 Safari/605.1.15")
  }

  @Test func applicationNameFallsBackWhenVersionIsMissingOrMalformed() {
    let fallback = BrowserUserAgent.fallbackApplicationName
    #expect(BrowserUserAgent.applicationName(safariVersion: nil) == fallback)
    #expect(BrowserUserAgent.applicationName(safariVersion: "") == fallback)
    #expect(BrowserUserAgent.applicationName(safariVersion: "beta.1") == fallback)
    #expect(BrowserUserAgent.applicationName(safariVersion: "0.9") == fallback)
    #expect(fallback.hasPrefix("Version/"))
    #expect(fallback.hasSuffix(" Safari/605.1.15"))
  }

  @MainActor
  @Test func paneConfigurationCarriesTheSafariApplicationName() throws {
    let name = try #require(BrowserContent.makeConfiguration().applicationNameForUserAgent)
    #expect(name == BrowserUserAgent.applicationName)
    #expect(name.hasPrefix("Version/"))
    #expect(name.hasSuffix(" Safari/605.1.15"))
  }
}
