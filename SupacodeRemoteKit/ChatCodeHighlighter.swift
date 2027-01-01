import Foundation

/// One run of a fenced code block, for the chat's syntax colors.
public struct ChatCodeToken: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case plain
    case keyword
    case string
    case comment
    case number
  }

  public var kind: Kind
  public var text: String

  public init(kind: Kind, text: String) {
    self.kind = kind
    self.text = text
  }
}

/// Colors a fenced code block the way Claude Code's terminal does: keywords,
/// strings, comments and numbers. One scanner serves every language, tuned by
/// a small per-family table; a fence with no known language stays plain.
public enum ChatCodeHighlighter {
  public static func tokens(_ code: String, language: String?) -> [ChatCodeToken] {
    guard !code.isEmpty else { return [] }
    guard let syntax = Syntax.named(language) else { return [ChatCodeToken(kind: .plain, text: code)] }
    var tokenizer = Tokenizer(chars: Array(code), syntax: syntax)
    return tokenizer.scan()
  }

  struct Syntax {
    var lineComment: String?
    var hasBlockComments = false
    var quotes: Set<Character>
    var keywords: Set<String>
    var ignoresCase = false

    static func named(_ language: String?) -> Syntax? {
      guard let name = language?.lowercased() else { return nil }
      switch name {
      case "swift", "c", "cpp", "c++", "h", "objc", "objective-c", "java", "csharp", "cs", "c#", "dart", "php":
        return Syntax(lineComment: "//", hasBlockComments: true, quotes: ["\"", "'"], keywords: codeKeywords)
      case "kotlin", "kt", "scala":
        return Syntax(lineComment: "//", hasBlockComments: true, quotes: ["\"", "'"], keywords: jvmKeywords)
      case "javascript", "js", "jsx", "typescript", "ts", "tsx":
        return Syntax(lineComment: "//", hasBlockComments: true, quotes: ["\"", "'", "`"], keywords: codeKeywords)
      case "go", "golang":
        return Syntax(lineComment: "//", hasBlockComments: true, quotes: ["\"", "'", "`"], keywords: goKeywords)
      case "rust", "rs":
        // A single quote is mostly a lifetime there.
        return Syntax(lineComment: "//", hasBlockComments: true, quotes: ["\""], keywords: rustKeywords)
      case "python", "py", "ruby", "rb", "bash", "sh", "zsh", "shell", "fish", "makefile", "make":
        return Syntax(lineComment: "#", quotes: ["\"", "'"], keywords: scriptKeywords)
      case "dockerfile", "docker":
        return Syntax(lineComment: "#", quotes: ["\"", "'"], keywords: dockerKeywords)
      case "yaml", "yml", "toml":
        return Syntax(lineComment: "#", quotes: ["\"", "'"], keywords: literalKeywords)
      case "json", "jsonc", "json5":
        return Syntax(lineComment: "//", hasBlockComments: true, quotes: ["\""], keywords: literalKeywords)
      case "sql":
        return Syntax(
          lineComment: "--", hasBlockComments: true, quotes: ["'"], keywords: sqlKeywords, ignoresCase: true)
      default:
        return nil
      }
    }

    static let codeKeywords: Set<String> = [
      "abstract", "actor", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "default",
      "defer", "deinit", "delete", "do", "else", "enum", "export", "extends", "extension", "extern", "false",
      "fileprivate", "final", "finally", "fn", "for", "func", "function", "guard", "if", "impl", "implements",
      "import", "in", "inout", "instanceof", "interface", "internal", "is", "let", "match", "mut", "mutating",
      "namespace", "new", "nil", "nonisolated", "null", "override", "package", "private", "protected", "protocol",
      "pub", "public", "return", "self", "static", "struct", "super", "switch", "this", "throw", "throws", "trait",
      "true", "try", "typealias", "typedef", "typeof", "undefined", "using", "var", "void", "where", "while",
      "yield",
    ]

    static let jvmKeywords: Set<String> = codeKeywords.union([
      "companion", "data", "def", "fun", "implicit", "lazy", "object", "sealed", "suspend", "type", "val", "when",
      "with",
    ])

    static let goKeywords: Set<String> = codeKeywords.union([
      "chan", "fallthrough", "go", "goto", "map", "range", "select", "type",
    ])

    static let rustKeywords: Set<String> = codeKeywords.union([
      "crate", "dyn", "loop", "mod", "move", "ref", "type", "unsafe", "use",
    ])

    // Instructions are upper case by convention; matching `run` too would color `npm run`.
    static let dockerKeywords: Set<String> = [
      "ADD", "ARG", "AS", "CMD", "COPY", "ENTRYPOINT", "ENV", "EXPOSE", "FROM", "HEALTHCHECK", "LABEL", "ONBUILD",
      "RUN", "SHELL", "STOPSIGNAL", "USER", "VOLUME", "WORKDIR",
    ]

    static let scriptKeywords: Set<String> = [
      "False", "None", "True", "and", "as", "assert", "async", "await", "begin", "break", "case", "class", "continue",
      "def", "del", "do", "done", "elif", "else", "elsif", "end", "ensure", "esac", "except", "export", "false", "fi",
      "finally", "for", "from", "function", "global", "if", "import", "in", "is", "lambda", "local", "module", "nil",
      "nonlocal", "not", "or", "pass", "raise", "require", "rescue", "return", "self", "then", "true", "try",
      "unless", "until", "while", "with", "yield",
    ]

    static let literalKeywords: Set<String> = ["true", "false", "null"]

    static let sqlKeywords: Set<String> = [
      "all", "alter", "and", "as", "asc", "begin", "between", "by", "case", "commit", "constraint", "create",
      "default", "delete", "desc", "distinct", "drop", "else", "end", "exists", "foreign", "from", "full", "group",
      "having", "in", "index", "inner", "insert", "into", "is", "join", "key", "left", "like", "limit", "not", "null",
      "offset", "on", "or", "order", "outer", "primary", "references", "right", "rollback", "select", "set", "table",
      "then", "union", "update", "values", "view", "when", "where", "with",
    ]
  }

  private struct Tokenizer {
    let chars: [Character]
    let syntax: Syntax
    var index = 0
    var plain = ""
    var tokens: [ChatCodeToken] = []

    mutating func scan() -> [ChatCodeToken] {
      while index < chars.count {
        if let end = commentEnd() {
          emit(.comment, upTo: end)
        } else if let end = stringEnd() {
          emit(.string, upTo: end)
        } else if let end = numberEnd() {
          emit(.number, upTo: end)
        } else if let end = wordEnd() {
          if isKeyword(upTo: end) {
            emit(.keyword, upTo: end)
          } else {
            plain += String(chars[index..<end])
            index = end
          }
        } else {
          plain.append(chars[index])
          index += 1
        }
      }
      flushPlain()
      return tokens
    }

    private mutating func flushPlain() {
      if !plain.isEmpty { tokens.append(ChatCodeToken(kind: .plain, text: plain)) }
      plain = ""
    }

    private mutating func emit(_ kind: ChatCodeToken.Kind, upTo end: Int) {
      flushPlain()
      tokens.append(ChatCodeToken(kind: kind, text: String(chars[index..<end])))
      index = end
    }

    private func matches(_ literal: String, at start: Int) -> Bool {
      var position = start
      for wanted in literal {
        guard position < chars.count, chars[position] == wanted else { return false }
        position += 1
      }
      return true
    }

    private static func isWord(_ char: Character) -> Bool {
      char.isLetter || char.isNumber || char == "_"
    }

    private func commentEnd() -> Int? {
      if syntax.hasBlockComments, matches("/*", at: index) {
        var end = index + 2
        while end < chars.count, !matches("*/", at: end) { end += 1 }
        return min(end + 2, chars.count)
      }
      guard let marker = syntax.lineComment, matches(marker, at: index) else { return nil }
      // `$#` and `${name#prefix}` in a shell aren't comments.
      if marker == "#", index > 0, !chars[index - 1].isWhitespace { return nil }
      var end = index
      while end < chars.count, !chars[end].isNewline { end += 1 }
      return end
    }

    /// A string closes on its own line, so a stray apostrophe stays plain.
    /// Triple quotes and backticks run across lines.
    private func stringEnd() -> Int? {
      let quote = chars[index]
      guard syntax.quotes.contains(quote) else { return nil }
      let triple = String(repeating: quote, count: 3)
      if quote != "`", matches(triple, at: index) {
        var end = index + 3
        while end < chars.count, !matches(triple, at: end) { end += 1 }
        return min(end + 3, chars.count)
      }
      var end = index + 1
      while end < chars.count {
        let char = chars[end]
        if char == "\\" {
          end += 2
        } else if char == quote {
          return end + 1
        } else if char.isNewline, quote != "`" {
          return nil
        } else {
          end += 1
        }
      }
      return nil
    }

    private func numberEnd() -> Int? {
      guard chars[index].isASCII, chars[index].isNumber else { return nil }
      var end = index + 1
      while end < chars.count {
        let isFraction = chars[end] == "." && end + 1 < chars.count && chars[end + 1].isNumber
        guard Self.isWord(chars[end]) || isFraction else { break }
        end += 1
      }
      return end
    }

    private func wordEnd() -> Int? {
      guard chars[index].isLetter || chars[index] == "_" else { return nil }
      var end = index + 1
      while end < chars.count, Self.isWord(chars[end]) { end += 1 }
      return end
    }

    /// A member (`.default`), a flag (`--for`) or a variable (`$in`) isn't a keyword.
    private func isKeyword(upTo end: Int) -> Bool {
      if index > 0, "-.$".contains(chars[index - 1]) { return false }
      let word = String(chars[index..<end])
      return syntax.keywords.contains(syntax.ignoresCase ? word.lowercased() : word)
    }
  }
}
