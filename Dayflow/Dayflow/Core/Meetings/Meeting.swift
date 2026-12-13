//
//  Meeting.swift
//  Dayflow
//
//  A meeting is one capture session: every transcript chunk recorded between
//  pressing Start (or a detected call starting) and the capture stopping.
//  Its editable parts (title, notes, summary) live in a `MeetingRecord`
//  beside the transcripts. Everything here is pure so it can be tested
//  without audio, the disk or a model.
//
//  The Markdown export follows Anarlog's MeetingExport::to_markdown
//  (crates/agent-access/src/lib.rs). Copyright (c) 2023-present Fastrepl,
//  Inc. Licensed under the MIT License; see THIRD_PARTY_NOTICES.md.
//

import Foundation

/// The user's and the model's parts of a meeting.
struct MeetingRecord: Codable, Equatable, Sendable {
  let id: UUID
  var title: String
  /// True once the user has typed a title, so a later summary never renames it.
  var titleEditedByUser: Bool
  var notes: String
  var summary: String?
  var templateId: String?
  var summarizedAt: Date?
  /// Timeline cards that got the summary, and the exact text they got, so a
  /// new summary replaces it instead of adding a second one.
  var linkedCardIds: [Int64]
  var linkedText: String?
  /// Last known end of the meeting.
  var endTs: Int

  init(
    id: UUID, title: String = "", titleEditedByUser: Bool = false, notes: String = "",
    summary: String? = nil, templateId: String? = nil, summarizedAt: Date? = nil,
    linkedCardIds: [Int64] = [], linkedText: String? = nil, endTs: Int
  ) {
    self.id = id
    self.title = title
    self.titleEditedByUser = titleEditedByUser
    self.notes = notes
    self.summary = summary
    self.templateId = templateId
    self.summarizedAt = summarizedAt
    self.linkedCardIds = linkedCardIds
    self.linkedText = linkedText
    self.endTs = endTs
  }
}

struct Meeting: Identifiable, Equatable, Sendable {
  let id: UUID
  let startTs: Int
  let endTs: Int
  let source: String?
  /// Speech from every chunk, in spoken order, consecutive lines from one
  /// speaker joined.
  let lines: [MeetingTranscriptSegment]
  var record: MeetingRecord

  var startDate: Date { Date(timeIntervalSince1970: TimeInterval(startTs)) }
  var endDate: Date { Date(timeIntervalSince1970: TimeInterval(endTs)) }

  var displayTitle: String {
    let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty { return title }
    if let source { return String(localized: "\(source) call") }
    return String(localized: "Meeting")
  }
}

enum MeetingAssembly {
  /// Groups transcript chunks into meetings by capture session, newest
  /// first. Chunks saved before sessions existed form a meeting each.
  static func meetings(
    from transcripts: [MeetingTranscript], records: [UUID: MeetingRecord],
    recordings: [MeetingRecording] = []
  ) -> [Meeting] {
    let groups = Dictionary(grouping: transcripts) { $0.sessionId ?? $0.id }
    let audioGroups = Dictionary(grouping: recordings, by: \.meetingId)
    return Set(groups.keys).union(audioGroups.keys).union(records.keys).map { id in
      let chunks = groups[id] ?? []
      let audio = audioGroups[id] ?? []
      let sorted = chunks.sorted { $0.startTs < $1.startTs }
      let startTs = (chunks.map(\.startTs)
        + audio.map { Int($0.startedAt.timeIntervalSince1970) }).min() ?? records[id]?.endTs ?? 0
      let endTs = (chunks.map(\.endTs)
        + audio.map { Int($0.endedAt.timeIntervalSince1970.rounded(.up)) }).max()
        ?? records[id]?.endTs ?? startTs
      let all = sorted.flatMap(\.segments)
      let lines = MeetingTranscriptMerge.interleave(
        me: all.filter { $0.speaker == .me }, others: all.filter { $0.speaker == .others })
      return Meeting(
        id: id, startTs: startTs, endTs: endTs,
        source: sorted.compactMap(\.source).first ?? audio.compactMap(\.source).first,
        lines: lines,
        record: records[id] ?? MeetingRecord(id: id, endTs: endTs))
    }
    .sorted { $0.startTs > $1.startTs }
  }
}

/// Adds independently owned meeting contributions without replacing the card's original content.
enum MeetingCardLink {
  struct Contribution: Codable {
    let meetingId: UUID
    let text: String
  }

  struct FieldState: Codable {
    var contributions: [Contribution] = []
    var generatedText = ""
    var detached = false

    mutating func update(
      existing: String, meetingId: UUID, text: String?, separator: String
    ) -> String {
      var range = existing.endIndex..<existing.endIndex
      if !generatedText.isEmpty {
        if existing.hasSuffix(generatedText) {
          range = existing.index(existing.endIndex, offsetBy: -generatedText.count)..<existing.endIndex
        } else if let match = existing.range(of: generatedText),
          match == existing.range(of: generatedText, options: .backwards)
        {
          range = match
        } else {
          // Edited or ambiguous generated text belongs to the user; never restore a stale version.
          detached = true
        }
      }
      let index = contributions.firstIndex { $0.meetingId == meetingId }
      if let text {
        let contribution = Contribution(meetingId: meetingId, text: text)
        if let index {
          contributions[index] = contribution
        } else {
          contributions.append(contribution)
        }
      } else if let index {
        contributions.remove(at: index)
      }
      guard !detached else {
        contributions = []
        generatedText = ""
        return existing
      }
      let base = String(existing[..<range.lowerBound])
      let trailing = String(existing[range.upperBound...])
      let body = contributions.map(\.text).joined(separator: separator)
      generatedText = body.isEmpty ? "" : (base.isEmpty ? "" : separator) + body
      return base + generatedText + trailing
    }
  }

  static func singleLine(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static func summaryLine(title: String, summary: String) -> String {
    singleLine(title) + ": " + String(singleLine(summary).prefix(400))
  }

  static let maxSummaryCharacters = 4_000

  /// Cards that share at least a minute with the meeting. System cards
  /// ("Processing failed") are skipped.
  static func overlappingCardIds(
    meetingStart: Int, meetingEnd: Int,
    cards: [(id: Int64, startTs: Int, endTs: Int, category: String)]
  ) -> [Int64] {
    cards
      .filter { card in
        card.category != "System"
          && min(card.endTs, meetingEnd) - max(card.startTs, meetingStart) >= 60
      }
      .sorted { $0.startTs < $1.startTs }
      .map(\.id)
  }

  static func block(title: String, summary: String) -> String {
    var body = summary.trimmingCharacters(in: .whitespacesAndNewlines)
    if body.count > maxSummaryCharacters {
      body = String(body.prefix(maxSummaryCharacters - 1)) + "…"
    }
    return String(localized: "Meeting summary: \(title)") + "\n" + body
  }
}

enum MeetingMarkdownExport {
  static func markdown(for meeting: Meeting, timeZone: TimeZone = .current) -> String {
    var sections = ["# " + meeting.displayTitle, metadata(meeting, timeZone: timeZone)]
    push(&sections, "Notes", meeting.record.notes)
    push(&sections, "Summary", meeting.record.summary ?? "")
    push(
      &sections, "Transcript",
      meeting.lines.map { "\($0.speaker.promptLabel): \($0.text)" }.joined(separator: "\n\n"))
    return sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
      + "\n"
  }

  static func fileName(for meeting: Meeting, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd HHmm"
    let unsafe = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines)
    let title = meeting.displayTitle.components(separatedBy: unsafe).joined(separator: " ")
    return "\(formatter.string(from: meeting.startDate)) \(title).md"
  }

  private static func metadata(_ meeting: Meeting, timeZone: TimeZone) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = timeZone
    var lines = [
      "- ID: `\(meeting.id.uuidString)`",
      "- Started: \(formatter.string(from: meeting.startDate))",
      "- Ended: \(formatter.string(from: meeting.endDate))",
    ]
    if let source = meeting.source { lines.append("- App: \(source)") }
    if let template = MeetingTemplates.template(id: meeting.record.templateId) {
      lines.append("- Template: \(template.title)")
    }
    return lines.joined(separator: "\n")
  }

  private static func push(_ sections: inout [String], _ title: String, _ body: String) {
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { sections.append("## \(title)\n\n\(trimmed)") }
  }
}
