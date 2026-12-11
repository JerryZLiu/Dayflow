//
//  MeetingQuery.swift
//  Dayflow
//
//  Read-only search over meetings and bounded rendering of their text. Pure
//  Foundation, no app types: the app compiles it for Chat, and the dayflow CLI
//  compiles the same file (tools/dayflow-cli/Sources/dayflow/MeetingQuery.swift
//  is a symlink to it) for its MCP tools. Each side builds `MeetingDigest`s
//  from its own view of the stored meetings. Audio never appears here.
//

import Foundation

/// The text of one meeting: what search and the bounded renderers read.
struct MeetingDigest: Equatable, Sendable {
  struct Line: Equatable, Sendable {
    /// "Me" (the user's microphone) or "Others" (the call's audio).
    let speaker: String
    /// Seconds since 1970 when the line was spoken.
    let start: TimeInterval
    let text: String
  }

  let id: UUID
  let startTs: Int
  let endTs: Int
  /// The call app, e.g. "Zoom"; nil for a manual recording.
  let source: String?
  let title: String
  let notes: String
  let summary: String
  let lines: [Line]

  var startDate: Date { Date(timeIntervalSince1970: TimeInterval(startTs)) }
  var endDate: Date { Date(timeIntervalSince1970: TimeInterval(endTs)) }
}

struct MeetingSearch: Equatable {
  /// Words to find in the title, app, notes, summary or transcript. Nil or
  /// empty lists meetings by time only.
  var text: String?
  var from: Date?
  var to: Date?
  var limit: Int = MeetingSearch.defaultLimit

  static let defaultLimit = 10
  static let maxLimit = 50
}

enum MeetingQuery {
  // MARK: Matching

  private static let stopwords: Set<String> = [
    "the", "and", "for", "with", "what", "was", "were", "who", "whom", "how", "did", "does",
    "about", "from", "that", "this", "these", "those", "there", "into", "have", "has", "had",
    "are", "our", "you", "your", "his", "her", "its", "they", "them", "when", "where", "which",
    "can", "could", "would", "should", "will", "any", "all", "some", "just", "tell", "give",
    "show", "please", "get", "got", "say", "said", "out", "over", "also", "then", "than",
  ]

  /// Lowercased words of three or more letters, without common stopwords.
  static func tokens(_ text: String) -> [String] {
    var seen = Set<String>()
    return text.lowercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { $0.count >= 3 && !stopwords.contains($0) && seen.insert($0).inserted }
  }

  /// Weighted hits: title 5, app 4, notes or summary 2, transcript 1, per token.
  static func score(_ meeting: MeetingDigest, tokens: [String]) -> Int {
    guard !tokens.isEmpty else { return 0 }
    let title = meeting.title.lowercased()
    let source = meeting.source?.lowercased() ?? ""
    let written = (meeting.notes + "\n" + meeting.summary).lowercased()
    var transcript: String?
    var total = 0
    for token in tokens {
      if title.contains(token) {
        total += 5
      } else if source.contains(token) {
        total += 4
      } else if written.contains(token) {
        total += 2
      } else {
        if transcript == nil {
          transcript = meeting.lines.map(\.text).joined(separator: "\n").lowercased()
        }
        if transcript!.contains(token) { total += 1 }
      }
    }
    return total
  }

  /// True when the meeting shares any time with `[from, to)`.
  static func overlaps(_ meeting: MeetingDigest, from: Date?, to: Date?) -> Bool {
    let start = TimeInterval(meeting.startTs)
    let end = TimeInterval(max(meeting.endTs, meeting.startTs + 1))
    if let from, end <= from.timeIntervalSince1970 { return false }
    if let to, start >= to.timeIntervalSince1970 { return false }
    return true
  }

  /// Meetings in the window that match the text, best match first (newest
  /// first without text), at most `search.limit`.
  static func search(_ meetings: [MeetingDigest], _ search: MeetingSearch) -> [MeetingDigest] {
    let limit = min(max(search.limit, 1), MeetingSearch.maxLimit)
    let inWindow = meetings.filter { overlaps($0, from: search.from, to: search.to) }
    let words = tokens(search.text ?? "")
    guard !words.isEmpty else {
      return Array(inWindow.sorted(by: newestFirst).prefix(limit))
    }
    return Array(
      inWindow
        .map { (meeting: $0, score: score($0, tokens: words)) }
        .filter { $0.score > 0 }
        .sorted { $0.score != $1.score ? $0.score > $1.score : newestFirst($0.meeting, $1.meeting) }
        .map(\.meeting)
        .prefix(limit))
  }

  private static func newestFirst(_ lhs: MeetingDigest, _ rhs: MeetingDigest) -> Bool {
    lhs.startTs != rhs.startTs ? lhs.startTs > rhs.startTs : lhs.id.uuidString < rhs.id.uuidString
  }

  /// A short excerpt around the first matching token, looking at the
  /// summary, then notes, then the transcript.
  static func snippet(_ meeting: MeetingDigest, text: String?, radius: Int = 80) -> String? {
    let words = tokens(text ?? "")
    guard !words.isEmpty else { return nil }
    let sources =
      [meeting.summary, meeting.notes]
      + meeting.lines.map { "\($0.speaker): \($0.text)" }
    for source in sources {
      let flat = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      for word in words {
        guard let match = flat.range(of: word, options: .caseInsensitive) else { continue }
        let start =
          flat.index(match.lowerBound, offsetBy: -radius, limitedBy: flat.startIndex)
          ?? flat.startIndex
        let end =
          flat.index(match.upperBound, offsetBy: radius, limitedBy: flat.endIndex) ?? flat.endIndex
        var excerpt = String(flat[start..<end])
        if start > flat.startIndex { excerpt = "…" + excerpt }
        if end < flat.endIndex { excerpt += "…" }
        return excerpt
      }
    }
    return nil
  }

  // MARK: Bounding

  /// `text` cut to `maxCharacters`, with an ellipsis when cut.
  static func clipped(_ text: String, maxCharacters: Int) -> (text: String, truncated: Bool) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > maxCharacters else { return (trimmed, false) }
    guard maxCharacters > 1 else { return ("…", true) }
    return (String(trimmed.prefix(maxCharacters - 1)) + "…", true)
  }

  struct BoundedTranscript: Equatable {
    /// Lines kept from the start of the meeting.
    let head: [MeetingDigest.Line]
    /// Lines kept from the end of the meeting.
    let tail: [MeetingDigest.Line]
    /// Lines dropped between head and tail.
    let omittedLines: Int

    var truncated: Bool { omittedLines > 0 }
  }

  /// Fits the transcript in `maxCharacters` (counting `speaker: text` per
  /// line) by keeping the opening and the closing of the meeting — where
  /// agendas, decisions and action items usually are — and dropping the
  /// middle. A single line longer than the budget is cut.
  static func bounded(_ lines: [MeetingDigest.Line], maxCharacters: Int) -> BoundedTranscript {
    func cost(_ line: MeetingDigest.Line) -> Int { line.speaker.count + 2 + line.text.count + 1 }
    let budget = max(0, maxCharacters)
    if lines.reduce(0, { $0 + cost($1) }) <= budget {
      return BoundedTranscript(head: lines, tail: [], omittedLines: 0)
    }

    var head: [MeetingDigest.Line] = []
    var tail: [MeetingDigest.Line] = []
    var used = 0
    var low = 0
    var high = lines.count - 1
    var takeHead = true
    while low <= high {
      let line = takeHead ? lines[low] : lines[high]
      guard used + cost(line) <= budget else { break }
      used += cost(line)
      if takeHead {
        head.append(line)
        low += 1
      } else {
        tail.insert(line, at: 0)
        high -= 1
      }
      takeHead.toggle()
    }
    if head.isEmpty, tail.isEmpty, let first = lines.first {
      let room = max(1, budget - first.speaker.count - 3)
      head = [
        MeetingDigest.Line(
          speaker: first.speaker, start: first.start,
          text: clipped(first.text, maxCharacters: room).text)
      ]
      low = 1
    }
    return BoundedTranscript(head: head, tail: tail, omittedLines: max(0, high - low + 1))
  }
}
