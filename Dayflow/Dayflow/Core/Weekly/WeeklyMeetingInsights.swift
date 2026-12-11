//
//  WeeklyMeetingInsights.swift
//  Dayflow
//
//  Rolls the week's meetings up for the weekly view: which meetings overlap
//  the selected week, in what order, and what of each one's existing summary
//  to show (a one-line overview, decisions and action items). Pure, so it can
//  be tested with fixtures; it never asks a model for anything.
//

import Foundation

struct WeeklyMeetingInsight: Identifiable, Equatable, Sendable {
  enum Status: Equatable, Sendable {
    case summarized
    case summarizing
    /// Has speech or notes but no summary yet.
    case unsummarized
    /// Nothing to summarize: no speech was transcribed and there are no notes.
    case noSpeech
  }

  let id: UUID
  let title: String
  let startDate: Date
  let endDate: Date
  let source: String?
  let status: Status
  let overview: String?
  let decisions: [String]
  let actionItems: [String]
}

enum WeeklyMeetingInsightsBuilder {
  /// Meetings that overlap `[weekStart, weekEnd)`, oldest first so the list
  /// reads Monday to Sunday.
  static func build(
    meetings: [Meeting], weekRange: WeeklyDateRange, summarizing: Set<UUID> = []
  ) -> [WeeklyMeetingInsight] {
    meetings
      .filter { overlaps($0, weekRange: weekRange) }
      .sorted { lhs, rhs in
        if lhs.startTs != rhs.startTs { return lhs.startTs < rhs.startTs }
        if lhs.endTs != rhs.endTs { return lhs.endTs < rhs.endTs }
        return lhs.id.uuidString < rhs.id.uuidString
      }
      .map { insight(for: $0, isSummarizing: summarizing.contains($0.id)) }
  }

  static func overlaps(_ meeting: Meeting, weekRange: WeeklyDateRange) -> Bool {
    let weekStart = Int(weekRange.weekStart.timeIntervalSince1970)
    let weekEnd = Int(weekRange.weekEnd.timeIntervalSince1970)
    // A zero-length meeting still occupies its start second.
    let meetingEnd = max(meeting.endTs, meeting.startTs + 1)
    return meeting.startTs < weekEnd && meetingEnd > weekStart
  }

  static func insight(for meeting: Meeting, isSummarizing: Bool) -> WeeklyMeetingInsight {
    let summary = meeting.record.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let digest = summary.isEmpty ? nil : MeetingSummaryDigest.digest(summary)
    let status: WeeklyMeetingInsight.Status
    if digest != nil {
      status = .summarized
    } else if isSummarizing {
      status = .summarizing
    } else if meeting.lines.isEmpty
      && meeting.record.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      status = .noSpeech
    } else {
      status = .unsummarized
    }
    return WeeklyMeetingInsight(
      id: meeting.id,
      title: meeting.displayTitle,
      startDate: meeting.startDate,
      endDate: meeting.endDate,
      source: meeting.source,
      status: status,
      overview: digest?.overview,
      decisions: digest?.decisions ?? [],
      actionItems: digest?.actionItems ?? [])
  }
}

/// Reads decisions and action items back out of a meeting summary. Summaries
/// are Markdown with one heading per section (see MeetingSummaryPrompt), so
/// sections are classified by their heading.
enum MeetingSummaryDigest {
  struct Digest: Equatable, Sendable {
    var overview: String?
    var decisions: [String]
    var actionItems: [String]
  }

  static let maxOverviewCharacters = 240

  private enum Kind { case other, decisions, actionItems }

  // Lowercased heading fragments. Action words win over decision words, so a
  // combined "Decisions & Action Items" section counts as action items.
  private static let actionKeywords = [
    "action", "next step", "follow-up", "follow up", "to-do", "todo", "task",
    "nächste schritte", "aufgabe", "maßnahme",
  ]
  private static let decisionKeywords = [
    "decision", "decided", "resolution", "entscheidung", "beschluss", "beschlüsse",
  ]

  static func digest(_ summary: String) -> Digest {
    var overviewCandidate: String?
    var decisions: [String] = []
    var actionItems: [String] = []
    var kind = Kind.other

    for rawLine in summary.components(separatedBy: .newlines) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      if let heading = heading(line) {
        kind = classify(heading)
        continue
      }
      // Nested bullets are detail; the weekly view keeps to top-level points.
      let indent = rawLine.prefix { $0 == " " || $0 == "\t" }.count
      guard indent < 2 else { continue }
      let text = itemText(line)
      guard !text.isEmpty else { continue }
      switch kind {
      case .decisions: decisions.append(text)
      case .actionItems: actionItems.append(text)
      case .other: if overviewCandidate == nil { overviewCandidate = text }
      }
    }
    return Digest(
      overview: overviewCandidate.map(shortened), decisions: decisions, actionItems: actionItems)
  }

  private static func heading(_ line: String) -> String? {
    if line.hasPrefix("#") {
      return line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
    }
    // A line that is only bold text, e.g. "**Next Steps**", acts as a heading.
    if line.count > 4, line.hasPrefix("**"), line.hasSuffix("**"),
      !line.dropFirst(2).dropLast(2).contains("**")
    {
      return String(line.dropFirst(2).dropLast(2)).trimmingCharacters(
        in: .whitespaces.union(CharacterSet(charactersIn: ":")))
    }
    return nil
  }

  private static func classify(_ heading: String) -> Kind {
    let lowered = heading.lowercased()
    func matches(_ keyword: String) -> Bool {
      lowered.range(
        of: "\\b" + NSRegularExpression.escapedPattern(for: keyword), options: .regularExpression)
        != nil
    }
    if actionKeywords.contains(where: matches) { return .actionItems }
    if decisionKeywords.contains(where: matches) { return .decisions }
    return .other
  }

  /// The line without its list marker or checkbox.
  private static func itemText(_ line: String) -> String {
    var text = Substring(line)
    if let first = text.first, "-*+•".contains(first), text.dropFirst().first == " " {
      text = text.dropFirst(2)
    } else if let dot = text.firstIndex(where: { $0 == "." || $0 == ")" }),
      !text[..<dot].isEmpty, text[..<dot].allSatisfy(\.isNumber),
      text[text.index(after: dot)...].first == " "
    {
      text = text[text.index(after: dot)...]
    }
    text = text.drop { $0 == " " }
    for box in ["[ ] ", "[x] ", "[X] "] where text.hasPrefix(box) {
      text = text.dropFirst(box.count)
    }
    return text.trimmingCharacters(in: .whitespaces)
  }

  private static func shortened(_ text: String) -> String {
    let plain = text.replacingOccurrences(of: "**", with: "")
      .replacingOccurrences(of: "__", with: "")
    guard plain.count > maxOverviewCharacters else { return plain }
    let cut = plain.prefix(maxOverviewCharacters - 1)
    let wordBoundary = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
    return wordBoundary.trimmingCharacters(
      in: .whitespacesAndNewlines.union(.punctuationCharacters))
      + "…"
  }
}
