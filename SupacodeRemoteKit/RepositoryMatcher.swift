import Foundation

/// Fork (remote voice): a repository a spoken request can name. The app caches
/// the list after each snapshot, so Siri can resolve names without the Mac.
public struct RemoteProject: Codable, Equatable, Hashable, Identifiable, Sendable {
  /// `RemoteRepository.id`, as `worktree-new -r` takes it.
  public var id: String
  public var name: String
  public var path: String
  public var remoteHost: String?

  public init(id: String, name: String, path: String, remoteHost: String? = nil) {
    self.id = id
    self.name = name
    self.path = path
    self.remoteHost = remoteHost
  }

  /// The git repositories in a snapshot; a plain folder can't have worktrees.
  public static func projects(in snapshot: RemoteSnapshot) -> [RemoteProject] {
    snapshot.repositories.filter(\.isGitRepository).map {
      RemoteProject(id: $0.id, name: $0.name, path: $0.path, remoteHost: $0.remoteHost)
    }
  }
}

/// Fork (remote voice): decides which project someone meant, and whether that
/// is certain enough to act on without asking.
public struct RepositoryMatcher: Sendable {
  public enum Match: Equatable, Sendable {
    /// One project clearly fits: go ahead.
    case confident(RemoteProject)
    /// Ask. A single project here means "is it this one?".
    case ambiguous([RemoteProject])
    case none
  }

  public var projects: [RemoteProject]

  public init(projects: [RemoteProject]) {
    self.projects = projects
  }

  // MARK: A name on its own.

  /// Matches a spoken name ("the billing API project").
  public func match(_ spoken: String) -> Match {
    let words = Self.nameWords(spoken)
    guard !words.isEmpty else { return .none }
    let compact = words.joined()

    // "website" for "acme-website", "acme" for "acme-website" and "acme-ledger".
    // A whole name is no exception: "acme" may still mean "acme-website".
    let exact = projects.filter { Self.compact($0.name) == compact }
    let containing = projects.filter { Self.contains(Self.words($0.name), words) && !exact.contains($0) }
    if !exact.isEmpty || !containing.isEmpty { return Self.decide(exact + containing) }

    // Extra words around a whole name; the longest name said wins.
    let said = projects.filter { Self.contains(words, Self.words($0.name)) }
    if let longest = said.map({ Self.compact($0.name).count }).max() {
      return Self.decide(said.filter { Self.compact($0.name).count == longest })
    }

    return closeSpelling(compact) ?? sharedWord(words)
  }

  /// The one project with exactly this name.
  public func wholeName(_ spoken: String) -> RemoteProject? {
    let compact = Self.nameWords(spoken).joined()
    let exact = projects.filter { Self.compact($0.name) == compact }
    return exact.count == 1 ? exact[0] : nil
  }

  /// Checks a project someone else picked (Siri) against the words the person
  /// used for it. Returns the projects to ask about, or none when the pick is
  /// certain. Without the words, only the picked name itself is checked.
  public func doubts(about picked: RemoteProject, said: String?) -> [RemoteProject] {
    let said = said.flatMap { Self.words($0).isEmpty ? nil : $0 } ?? picked.name
    let fitting: [RemoteProject]
    switch match(said) {
    case .confident(let project): fitting = [project]
    case .ambiguous(let projects): fitting = projects
    case .none: fitting = Array(suggestions(for: said, limit: 3))
    }
    let choices = [picked] + fitting.filter { $0.id != picked.id }
    return choices.count > 1 ? choices : []
  }

  /// The closest projects to offer when nothing matched.
  public func suggestions(for spoken: String, limit: Int = 5) -> [RemoteProject] {
    let compact = Self.nameWords(spoken).joined()
    return Array(
      projects
        .map { ($0, Self.distance(Self.compact($0.name), compact)) }
        .sorted { ($0.1, $0.0.name) < ($1.1, $1.0.name) }
        .prefix(limit).map(\.0))
  }

  // MARK: A whole request.

  /// Finds the project in a longer transcript ("start a session in the billing
  /// API project, let's fix the retry"). A name right before "project" or
  /// "repo" outranks one mentioned in passing.
  public func match(inTranscript transcript: String) -> Match {
    let words = Array(Self.words(transcript).prefix(Self.transcriptWordLimit))
    var fallback = Match.none
    for index in words.indices where Self.cues.contains(words[index]) {
      let before = words[..<index].suffix(Self.longestName)
      let phrase = before.reversed().prefix { !Self.boundaries.contains($0) }.reversed()
      guard !phrase.isEmpty else { continue }
      switch match(phrase.joined(separator: " ")) {
      case .confident(let project): return .confident(project)
      case .ambiguous(let candidates): if fallback == .none { fallback = .ambiguous(candidates) }
      case .none: break
      }
    }
    if fallback != .none { return fallback }
    let mentioned = mentions(in: words)
    if mentioned.count == 1 { return match(mentioned[0].name) }
    return Self.decide(mentioned)
  }

  /// Projects whose whole name is said, dropping a name that is only part of a
  /// longer one said in the same place.
  private func mentions(in words: [String]) -> [RemoteProject] {
    var found: [(project: RemoteProject, range: Range<Int>)] = []
    for start in words.indices {
      var joined = ""
      for end in start..<min(start + Self.longestName, words.count) {
        joined += words[end]
        for project in projects where Self.compact(project.name) == joined {
          found.append((project, start..<(end + 1)))
        }
      }
    }
    let widest = found.filter { candidate in
      !found.contains {
        $0.range != candidate.range && $0.range.lowerBound <= candidate.range.lowerBound
          && $0.range.upperBound >= candidate.range.upperBound
      }
    }
    var seen: Set<String> = []
    return widest.map(\.project).filter { seen.insert($0.id).inserted }
  }

  // MARK: Looser matches.

  /// A misheard name. One letter off in a longer name is certain enough;
  /// anything further only gets offered.
  private func closeSpelling(_ compact: String) -> Match? {
    guard compact.count >= 4 else { return nil }
    let close = projects.map { ($0, Self.distance(Self.compact($0.name), compact)) }
      .filter { $0.1 <= max(1, compact.count / 4) }
      .sorted { $0.1 < $1.1 }
    guard let best = close.first else { return nil }
    if close.count == 1, best.1 == 1, compact.count >= 6 { return .confident(best.0) }
    return .ambiguous(close.map(\.0))
  }

  private func sharedWord(_ words: [String]) -> Match {
    let said = Set(words.filter { $0.count > 1 })
    let sharing = projects.filter { !said.isDisjoint(with: Self.words($0.name)) }
    return sharing.isEmpty ? .none : .ambiguous(sharing)
  }

  private static func decide(_ candidates: [RemoteProject]) -> Match {
    switch candidates.count {
    case 0: .none
    case 1: .confident(candidates[0])
    default: .ambiguous(candidates)
    }
  }

  // MARK: Words.

  private static let transcriptWordLimit = 60
  /// Longest project name, in spoken words, looked for in a transcript.
  private static let longestName = 6
  private static let cues: Set<String> = ["project", "repo", "repository", "codebase"]
  private static let fillers: Set<String> = [
    "the", "my", "our", "a", "an", "in", "on", "for", "to", "project", "repo", "repository", "codebase",
  ]
  /// Words that end a name when reading back from "project".
  private static let boundaries: Set<String> = [
    "the", "my", "our", "a", "an", "in", "on", "for", "to", "of", "this", "that", "new", "session", "and",
  ]

  /// "acme-WebSite" → ["acme", "web", "site"].
  static func words(_ text: String) -> [String] {
    var words: [String] = []
    var current = ""
    var previous: Character?
    func flush() {
      if !current.isEmpty { words.append(current.lowercased()) }
      current = ""
    }
    for character in text.folding(options: .diacriticInsensitive, locale: nil) {
      guard character.isLetter || character.isNumber else {
        // "let's" stays one word.
        if character != "'" && character != "’" { flush() }
        previous = nil
        continue
      }
      if let previous, previous.isLowercase, character.isUppercase { flush() }
      current.append(character)
      previous = character
    }
    flush()
    return words
  }

  static func compact(_ text: String) -> String { words(text).joined() }

  /// The spoken words without "the … project", unless nothing else was said.
  private static func nameWords(_ spoken: String) -> [String] {
    let all = words(spoken)
    let kept = all.filter { !fillers.contains($0) }
    return kept.isEmpty ? all : kept
  }

  /// Whether `needle` appears in `haystack` on word boundaries, however either
  /// one is spaced ("bill ing" is still "billing").
  private static func contains(_ haystack: [String], _ needle: [String]) -> Bool {
    let target = needle.joined()
    guard !target.isEmpty else { return false }
    for start in haystack.indices {
      var joined = ""
      for word in haystack[start...] {
        joined += word
        if joined == target { return true }
        if joined.count >= target.count { break }
      }
    }
    return false
  }

  /// Levenshtein distance.
  static func distance(_ lhs: String, _ rhs: String) -> Int {
    let lhs = Array(lhs)
    let rhs = Array(rhs)
    guard !lhs.isEmpty else { return rhs.count }
    guard !rhs.isEmpty else { return lhs.count }
    var row = Array(0...rhs.count)
    for (i, left) in lhs.enumerated() {
      var diagonal = row[0]
      row[0] = i + 1
      for (j, right) in rhs.enumerated() {
        let next = min(row[j] + 1, row[j + 1] + 1, diagonal + (left == right ? 0 : 1))
        diagonal = row[j + 1]
        row[j + 1] = next
      }
    }
    return row[rhs.count]
  }
}
