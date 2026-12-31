import Foundation
import SupacodeRemoteKit
import Testing

/// Fork (remote voice): which project a spoken request means. Synthetic names only.
struct RepositoryMatcherTests {
  nonisolated static func project(_ name: String, path: String? = nil) -> RemoteProject {
    let path = path ?? "/code/\(name)"
    return RemoteProject(id: path, name: name, path: path)
  }

  static let matcher = RepositoryMatcher(
    projects: [
      "orchard", "Orion", "orion-agent", "acme-website", "acme-ledger", "synth-mods", "synth-MCP", "billingApi",
      "lighthouse",
    ].map { project($0) })

  private func names(_ match: RepositoryMatcher.Match) -> [String] {
    switch match {
    case .confident(let project): ["=\(project.name)"]
    case .ambiguous(let projects): projects.map(\.name)
    case .none: []
    }
  }

  @Test(arguments: [
    ("orchard", "orchard"),
    ("the Orchard project", "orchard"),
    ("synth MCP", "synth-MCP"),
    ("synth m c p", "synth-MCP"),
    ("billing API", "billingApi"),
    ("light house", "lighthouse"),
    ("website", "acme-website"),
    ("orion agent", "orion-agent"),
    ("the orchard backend thing", "orchard"),
    ("orchards", "orchard"),
  ])
  func oneClearProjectIsConfident(spoken: String, expected: String) {
    #expect(names(Self.matcher.match(spoken)) == ["=\(expected)"])
  }

  /// "orion" could mean "Orion" or "orion-agent", even though one is the whole name.
  @Test(arguments: ["orion", "the Orion project"])
  func aNameInsideALongerNameAsks(spoken: String) {
    #expect(names(Self.matcher.match(spoken)) == ["Orion", "orion-agent"])
  }

  @Test func aWholeNameIsFoundInsideAPhrase() {
    #expect(Self.matcher.wholeName("the Orion project")?.name == "Orion")
    #expect(Self.matcher.wholeName("acme") == nil)
  }

  /// Siri's pick, the words said, and the projects to ask about.
  @Test(arguments: [
    ("orchard", "Orchard", []),
    ("orchard", nil, []),
    ("orchard", " ", []),
    ("acme-website", "the website", []),
    ("orion-agent", "orion agent", []),
    // Two letters off, but Siri and the spelling point to the same one.
    ("orchard", "orcherds", []),
    // A guess at a vague name.
    ("synth-mods", "synth", ["synth-mods", "synth-MCP"]),
    ("Orion", "orion", ["Orion", "orion-agent"]),
    ("Orion", nil, ["Orion", "orion-agent"]),
    // Siri heard something else than what was said.
    ("lighthouse", "orchard", ["lighthouse", "orchard"]),
  ] as [(String, String?, [String])])
  func checksAPickAgainstTheWordsSaid(picked: String, said: String?, asks: [String]) throws {
    let project = try #require(Self.matcher.wholeName(picked))
    #expect(Self.matcher.doubts(about: project, said: said).map(\.name) == asks)
  }

  @Test func wordsThatFitNothingAsk() throws {
    let project = try #require(Self.matcher.wholeName("orchard"))
    let asks = Self.matcher.doubts(about: project, said: "zebra crossing").map(\.name)
    #expect(asks.first == "orchard")
    #expect(asks.count > 1)
  }

  @Test(arguments: [
    ("the acme project", ["acme-website", "acme-ledger"]),
    ("synth", ["synth-mods", "synth-MCP"]),
    ("acme billing thing", ["acme-website", "acme-ledger", "billingApi"]),
  ])
  func severalFitsAsk(spoken: String, expected: [String]) {
    #expect(names(Self.matcher.match(spoken)) == expected)
  }

  /// Two letters off is a guess, so it is offered rather than started.
  @Test func aFartherMishearingIsOfferedNotStarted() {
    #expect(names(Self.matcher.match("orcherds")) == ["orchard"])
  }

  @Test func twoFoldersWithOneNameAsk() {
    let twins = RepositoryMatcher(projects: [
      Self.project("api", path: "/one/api"), Self.project("api", path: "/two/api"),
    ])
    #expect(names(twins.match("api")) == ["api", "api"])
  }

  @Test(arguments: ["", "the project", "zebra crossing"])
  func nothingFits(spoken: String) {
    #expect(Self.matcher.match(spoken) == .none)
  }

  @Test func suggestionsStartWithTheClosestName() {
    #expect(Self.matcher.suggestions(for: "lighthorse", limit: 2).first?.name == "lighthouse")
    #expect(Self.matcher.suggestions(for: "lighthorse", limit: 2).count == 2)
  }

  // MARK: Transcripts.

  @Test(arguments: [
    ("Could you start a new session in the Orchard project? Let's work on retries.", "orchard"),
    ("start a session in synth MCP and fix the socket", "synth-MCP"),
    ("in orion agent, let's tidy the logs", "orion-agent"),
    ("In the website repo, change the footer like we did in orchard", "acme-website"),
  ])
  func findsTheProjectInARequest(transcript: String, expected: String) {
    #expect(names(Self.matcher.match(inTranscript: transcript)) == ["=\(expected)"])
  }

  @Test func aVagueProjectInARequestAsks() {
    #expect(
      names(Self.matcher.match(inTranscript: "start something in the acme project please"))
        == ["acme-website", "acme-ledger"])
  }

  @Test(arguments: ["in orion, let's tidy the logs", "start a session in the orion project, let's tidy the logs"])
  func aNameInsideALongerNameAsksInARequest(transcript: String) {
    #expect(names(Self.matcher.match(inTranscript: transcript)) == ["Orion", "orion-agent"])
  }

  @Test func twoNamesInPassingAsk() {
    #expect(
      names(Self.matcher.match(inTranscript: "copy the theme from orchard to lighthouse")) == [
        "orchard", "lighthouse",
      ])
  }

  @Test func aRequestWithoutAProjectFindsNone() {
    #expect(Self.matcher.match(inTranscript: "let's fix the login retry") == .none)
  }

  @Test func plainFoldersAreLeftOut() {
    let snapshot = RemoteSnapshot(
      hostName: "Test Mac", generatedAt: Date(timeIntervalSince1970: 0),
      repositories: [
        RemoteRepository(
          id: "a", name: "orchard", path: "/a", remoteHost: nil, isGitRepository: true, worktrees: []),
        RemoteRepository(id: "b", name: "notes", path: "/b", remoteHost: nil, isGitRepository: false, worktrees: []),
      ])
    #expect(RemoteProject.projects(in: snapshot).map(\.name) == ["orchard"])
  }
}
