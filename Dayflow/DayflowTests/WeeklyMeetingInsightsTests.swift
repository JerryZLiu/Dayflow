import XCTest

@testable import Dayflow

final class WeeklyMeetingInsightsTests: XCTestCase {
  // Monday 2026-12-07 04:00 UTC to the next Monday 04:00 UTC.
  private let week = WeeklyDateRange(
    weekStart: Date(timeIntervalSince1970: 1_796_616_000),
    weekEnd: Date(timeIntervalSince1970: 1_796_616_000 + 7 * 86_400))

  private var weekStart: Int { Int(week.weekStart.timeIntervalSince1970) }
  private var weekEnd: Int { Int(week.weekEnd.timeIntervalSince1970) }

  private func meeting(
    _ start: Int, _ end: Int, id: UUID = UUID(), title: String = "", summary: String? = nil,
    notes: String = "", hasSpeech: Bool = true
  ) -> Meeting {
    Meeting(
      id: id, startTs: start, endTs: end, source: "Zoom",
      lines: hasSpeech
        ? [MeetingTranscriptSegment(speaker: .me, start: TimeInterval(start), text: "Hi")] : [],
      record: MeetingRecord(id: id, title: title, notes: notes, summary: summary, endTs: end))
  }

  // MARK: Week range

  func testIncludesMeetingsOverlappingTheWeekOnly() {
    let before = meeting(weekStart - 3_600, weekStart - 60, title: "Before")
    let endsAtStart = meeting(weekStart - 600, weekStart, title: "Ends at start")
    let crossesStart = meeting(weekStart - 600, weekStart + 600, title: "Crosses start")
    let inside = meeting(weekStart + 86_400, weekStart + 90_000, title: "Inside")
    let crossesEnd = meeting(weekEnd - 600, weekEnd + 600, title: "Crosses end")
    let startsAtEnd = meeting(weekEnd, weekEnd + 600, title: "Starts at end")
    let instantAtStart = meeting(weekStart, weekStart, title: "Instant")

    let titles = WeeklyMeetingInsightsBuilder.build(
      meetings: [
        before, endsAtStart, crossesStart, inside, crossesEnd, startsAtEnd, instantAtStart,
      ],
      weekRange: week
    ).map(\.title)

    XCTAssertEqual(titles, ["Crosses start", "Instant", "Inside", "Crosses end"])
  }

  // MARK: Ordering

  func testOrdersOldestFirstWithStableTies() {
    let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    // MeetingAssembly hands meetings over newest first.
    let input = [
      meeting(weekStart + 7_200, weekStart + 9_000, title: "Late"),
      meeting(weekStart + 3_600, weekStart + 5_400, id: b, title: "Tie B"),
      meeting(weekStart + 3_600, weekStart + 4_000, title: "Short"),
      meeting(weekStart + 3_600, weekStart + 5_400, id: a, title: "Tie A"),
    ]
    XCTAssertEqual(
      WeeklyMeetingInsightsBuilder.build(meetings: input, weekRange: week).map(\.title),
      ["Short", "Tie A", "Tie B", "Late"])
  }

  // MARK: Content

  func testProjectsOverviewDecisionsAndActionItemsFromSummary() {
    let summary = """
      # Roadmap review
      - Agreed the **Q1 scope** is search and sync
      - Mobile slipped to Q2
        - Nested detail stays out

      # Decisions Made
      - Ship sync behind a flag
      * Drop the legacy importer

      # Transaction volume
      - Up 4% week over week

      # Next Steps
      1. [ ] Anna drafts the rollout plan by Friday
      2) Ben books the design review
      """
    let insight = WeeklyMeetingInsightsBuilder.build(
      meetings: [meeting(weekStart + 60, weekStart + 3_600, title: "Roadmap", summary: summary)],
      weekRange: week
    ).first

    XCTAssertEqual(insight?.status, .summarized)
    XCTAssertEqual(insight?.title, "Roadmap")
    XCTAssertEqual(insight?.overview, "Agreed the Q1 scope is search and sync")
    XCTAssertEqual(insight?.decisions, ["Ship sync behind a flag", "Drop the legacy importer"])
    XCTAssertEqual(
      insight?.actionItems,
      ["Anna drafts the rollout plan by Friday", "Ben books the design review"])
  }

  func testCombinedSectionsAndBoldHeadingsAreActionItems() {
    let digest = MeetingSummaryDigest.digest(
      """
      **Overview**
      Short sync on hiring.

      ## Decisions & Action Items
      - Open two backend roles
      """)
    XCTAssertEqual(digest.overview, "Short sync on hiring.")
    XCTAssertEqual(digest.decisions, [])
    XCTAssertEqual(digest.actionItems, ["Open two backend roles"])
  }

  func testOverviewIsShortenedAtAWordBoundary() {
    let long = Array(repeating: "word", count: 100).joined(separator: " ")
    let overview = MeetingSummaryDigest.digest("# Topic\n- \(long)").overview ?? ""
    XCTAssertLessThanOrEqual(overview.count, MeetingSummaryDigest.maxOverviewCharacters)
    XCTAssertTrue(overview.hasSuffix("word…"))
  }

  func testStatusForMeetingsWithoutSummary() {
    let summarizing = meeting(weekStart + 60, weekStart + 600, title: "Summarizing")
    let pending = meeting(weekStart + 700, weekStart + 900, title: "Pending")
    let notesOnly = meeting(
      weekStart + 1_000, weekStart + 1_200, title: "Notes", notes: "Agenda", hasSpeech: false)
    let silent = meeting(weekStart + 1_300, weekStart + 1_400, title: "Silent", hasSpeech: false)
    let blankSummary = meeting(
      weekStart + 1_500, weekStart + 1_600, title: "Blank", summary: "  \n", hasSpeech: true)

    let insights = WeeklyMeetingInsightsBuilder.build(
      meetings: [summarizing, pending, notesOnly, silent, blankSummary], weekRange: week,
      summarizing: [summarizing.id])

    XCTAssertEqual(
      insights.map(\.status),
      [.summarizing, .unsummarized, .unsummarized, .noSpeech, .unsummarized])
    XCTAssertTrue(insights.allSatisfy { $0.overview == nil && $0.decisions.isEmpty })
  }

  func testUntitledMeetingFallsBackToDisplayTitleAndKeepsTranscriptOut() {
    let insight = WeeklyMeetingInsightsBuilder.build(
      meetings: [meeting(weekStart + 60, weekStart + 600, summary: "# Notes\n- Point")],
      weekRange: week
    ).first
    XCTAssertEqual(insight?.title, "Zoom call")
    XCTAssertEqual(insight?.overview, "Point")
    XCTAssertFalse(String(describing: insight).contains("Hi"))
  }
}
