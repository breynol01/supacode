import Foundation

/// One block of a chat reply's Markdown. Inline syntax stays in the text for
/// the view's `AttributedString(markdown:)`.
public enum ChatMarkdownBlock: Equatable, Sendable {
  case paragraph(String)
  case heading(level: Int, text: String)
  /// `language` is the fence's info word ("swift"), for `ChatCodeHighlighter`.
  case code(String, language: String? = nil)
  case quote(String)
  /// `marker` is "•", the item's own number ("2."), or a task box ("☐" / "☑").
  case listItem(depth: Int, marker: String, text: String)
  case table(header: [String], rows: [[String]])
  case rule
}

/// Splits a reply into the blocks Claude Code's terminal renderer draws:
/// headings, fenced code, block quotes, nested lists, tables and rules.
public enum ChatMarkdown {
  public static func blocks(_ text: String) -> [ChatMarkdownBlock] {
    let lines = text.components(separatedBy: "\n")
    var blocks: [ChatMarkdownBlock] = []
    var paragraph: [String] = []
    // Indents of the open list's levels, outermost first.
    var listIndents: [Int] = []
    var afterBlank = false

    func flush() {
      if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
      paragraph = []
    }

    var index = 0
    while index < lines.count {
      let line = lines[index]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      index += 1

      if trimmed.isEmpty {
        flush()
        afterBlank = true
        continue
      }
      defer { afterBlank = false }

      if trimmed.hasPrefix("```") {
        flush()
        listIndents = []
        let language = trimmed.drop { $0 == "`" }.split(separator: " ").first.map(String.init)
        var code: [String] = []
        while index < lines.count {
          let next = lines[index]
          index += 1
          if next.trimmingCharacters(in: .whitespaces).hasPrefix("```") { break }
          code.append(next)
        }
        let body = code.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !body.isEmpty { blocks.append(.code(body, language: language)) }
        continue
      }

      if let item = listItem(line) {
        flush()
        while let last = listIndents.last, item.indent < last { listIndents.removeLast() }
        if listIndents.last.map({ item.indent > $0 }) ?? true { listIndents.append(item.indent) }
        blocks.append(.listItem(depth: listIndents.count - 1, marker: item.marker, text: item.text))
        continue
      }

      // A wrapped list item: the next line, indented or not, belongs to it.
      if !afterBlank, paragraph.isEmpty, !listIndents.isEmpty,
        case .listItem(let depth, let marker, let text) = blocks.last, !startsBlock(trimmed)
      {
        blocks[blocks.count - 1] = .listItem(depth: depth, marker: marker, text: text + " " + trimmed)
        continue
      }
      listIndents = []

      if let block = heading(trimmed) {
        flush()
        blocks.append(block)
        continue
      }

      if isRule(trimmed) {
        flush()
        blocks.append(.rule)
        continue
      }

      if trimmed.hasPrefix(">") {
        flush()
        var quote = [unquoted(trimmed)]
        while index < lines.count {
          let next = lines[index].trimmingCharacters(in: .whitespaces)
          guard next.hasPrefix(">") else { break }
          quote.append(unquoted(next))
          index += 1
        }
        blocks.append(.quote(quote.joined(separator: "\n")))
        continue
      }

      if trimmed.contains("|"), index < lines.count, isTableDelimiter(lines[index]) {
        flush()
        let header = cells(trimmed)
        index += 1
        var rows: [[String]] = []
        while index < lines.count {
          let next = lines[index].trimmingCharacters(in: .whitespaces)
          guard !next.isEmpty, next.contains("|") else { break }
          var row = Array(cells(next).prefix(header.count))
          row += Array(repeating: "", count: header.count - row.count)
          rows.append(row)
          index += 1
        }
        blocks.append(.table(header: header, rows: rows))
        continue
      }

      paragraph.append(line)
    }
    flush()
    return blocks
  }

  private static func startsBlock(_ trimmed: String) -> Bool {
    trimmed.hasPrefix(">") || trimmed.hasPrefix("```") || trimmed.hasPrefix("|") || heading(trimmed) != nil
      || isRule(trimmed)
  }

  private static func heading(_ trimmed: String) -> ChatMarkdownBlock? {
    let level = trimmed.prefix { $0 == "#" }.count
    guard (1...6).contains(level) else { return nil }
    let rest = trimmed.dropFirst(level)
    guard rest.first == " " else { return nil }
    return .heading(level: level, text: rest.trimmingCharacters(in: .whitespaces))
  }

  private static func isRule(_ trimmed: String) -> Bool {
    let marks = trimmed.filter { $0 != " " }
    guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
    return marks.allSatisfy { $0 == first }
  }

  private static func unquoted(_ trimmed: String) -> String {
    let rest = trimmed.dropFirst()
    return String(rest.first == " " ? rest.dropFirst() : rest)
  }

  /// `- item`, `* item`, `+ item`, `1. item`, `1) item`, `- [ ] task`.
  private static func listItem(_ line: String) -> (indent: Int, marker: String, text: String)? {
    var indent = 0
    var rest = Substring(line)
    while let first = rest.first, first == " " || first == "\t" {
      indent += first == "\t" ? 4 : 1
      rest = rest.dropFirst()
    }
    if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
      // "- - -" and "* * *" are rules.
      guard !isRule(String(rest)) else { return nil }
      var text = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
      var marker = "•"
      for (box, mark) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where text.hasPrefix(box) {
        marker = mark
        text = String(text.dropFirst(box.count))
      }
      return (indent, marker, text)
    }
    let digits = rest.prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, digits.count <= 9 else { return nil }
    let after = rest.dropFirst(digits.count)
    guard let delimiter = after.first, delimiter == "." || delimiter == ")", after.dropFirst().first == " " else {
      return nil
    }
    return (indent, "\(digits).", after.dropFirst(2).trimmingCharacters(in: .whitespaces))
  }

  /// `|---|:--:|` under a table's header row.
  private static func isTableDelimiter(_ line: String) -> Bool {
    let row = cells(line.trimmingCharacters(in: .whitespaces))
    guard line.contains("-"), !row.isEmpty else { return false }
    return row.allSatisfy { cell in
      cell.contains("-") && cell.allSatisfy { $0 == "-" || $0 == ":" }
    }
  }

  private static func cells(_ trimmed: String) -> [String] {
    let placeholder = "\u{0}"
    var row = Substring(trimmed.replacing("\\|", with: placeholder))
    if row.hasPrefix("|") { row = row.dropFirst() }
    if row.hasSuffix("|") { row = row.dropLast() }
    return row.split(separator: "|", omittingEmptySubsequences: false).map {
      $0.trimmingCharacters(in: .whitespaces).replacing(placeholder, with: "|")
    }
  }
}
