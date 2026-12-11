import XCTest

@testable import Dayflow

final class WorkflowInsightsDetectorTests: XCTestCase {
  func testRepeatedSimilarTitlesAcrossDaysBecomeCandidateWithEvidence() {
    let cards = [
      card(day: "2026-02-02", ts: 1, title: "Export weekly sales report to Excel", app: "Excel"),
      card(day: "2026-02-03", ts: 2, title: "Exported weekly sales report in Excel", app: "Excel"),
      card(day: "2026-02-04", ts: 3, title: "Export weekly sales report", app: "Excel"),
      card(day: "2026-02-04", ts: 4, title: "Reviewed pull request comments", app: "Safari"),
    ]

    let candidates = WorkflowInsightsDetector.detect(cards: cards)
      .filter { $0.kind == .repeatedActivity }

    XCTAssertEqual(candidates.count, 1)
    XCTAssertEqual(candidates.first?.occurrenceCount, 3)
    XCTAssertEqual(candidates.first?.dayCount, 3)
    XCTAssertEqual(candidates.first?.evidence.map(\.ref), ["C1", "C2", "C3"])
  }

  func testRepetitionOnSingleDayIsIgnored() {
    let cards = (0..<4).map {
      card(day: "2026-02-02", ts: $0, title: "Export weekly sales report", app: "Excel")
    }

    XCTAssertTrue(WorkflowInsightsDetector.detect(cards: cards).isEmpty)
  }

  func testRecurringAppHandOffBecomesSequenceCandidate() {
    var cards: [TimelineCard] = []
    var ts = 0
    for day in ["2026-02-02", "2026-02-03", "2026-02-04"] {
      for (title, app) in [("Read invoice email", "Mail"), ("Typed invoice amounts", "Numbers")] {
        ts += 1
        cards.append(card(day: day, ts: ts, title: "\(title) \(day)", app: app))
      }
    }

    let sequence = WorkflowInsightsDetector.detect(cards: cards)
      .first { $0.kind == .appSequence }

    XCTAssertEqual(sequence?.label, "Mail → Numbers")
    XCTAssertEqual(sequence?.occurrenceCount, 3)
    XCTAssertEqual(sequence?.dayCount, 3)
  }

  func testSystemAndIdleCardsAreIgnored() {
    let cards = ["2026-02-02", "2026-02-03", "2026-02-04"].enumerated().flatMap { index, day in
      [
        card(day: day, ts: index * 2, title: "Processing failed batch", app: nil, category: "System"),
        card(day: day, ts: index * 2 + 1, title: "Away from computer screen", app: nil, category: "Idle"),
      ]
    }

    XCTAssertTrue(WorkflowInsightsDetector.detect(cards: cards).isEmpty)
  }

  func testParseKeepsOnlyCitedEvidenceAndCapsSuggestions() throws {
    let candidates = (1...4).map { index in
      WorkflowCandidate(
        id: "p\(index)", kind: .repeatedActivity, label: "Task \(index)",
        occurrenceCount: 3, dayCount: 3,
        evidence: (1...3).map {
          WorkflowEvidence(
            ref: "C\(index)\($0)", day: "2026-02-0\($0)", startTimestamp: "9:00 AM",
            title: "Task \(index)", summary: "", app: nil)
        })
    }
    let response = """
      Sure: {"suggestions":[
        {"pattern_id":"p1","title":"A","automation":"Do A","evidence":["C11","C12","C99"]},
        {"pattern_id":"unknown","title":"X","automation":"Do X","evidence":["C11","C12"]},
        {"pattern_id":"p2","title":"B","automation":"Do B","evidence":["C21"]},
        {"pattern_id":"p3","title":"C","automation":"Do C","evidence":["C31","C32"]},
        {"pattern_id":"p4","title":"D","automation":"Do D","evidence":["C41","C42"]},
        {"pattern_id":"p1","title":"A2","automation":"Again","evidence":["C11","C13"]}
      ]}
      """

    let suggestions = try WorkflowInsightsGenerator.parse(response, candidates: candidates)

    XCTAssertEqual(suggestions.map(\.id), ["p1", "p3", "p4"])
    XCTAssertEqual(suggestions.first?.evidence.map(\.ref), ["C11", "C12"])
  }

  private func card(
    day: String, ts: Int, title: String, app: String?, category: String = "Work"
  ) -> TimelineCard {
    TimelineCard(
      recordId: Int64(ts), batchId: nil,
      startTimestamp: "9:00 AM", endTimestamp: "9:30 AM",
      category: category, subcategory: "", title: title, summary: "",
      detailedSummary: "", day: day, distractions: nil, videoSummaryURL: nil,
      otherVideoSummaryURLs: nil, appSites: AppSites(primary: app, secondary: nil),
      startTs: ts, endTs: ts + 1)
  }
}
