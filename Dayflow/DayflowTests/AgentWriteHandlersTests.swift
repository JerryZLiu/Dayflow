import XCTest

@testable import Dayflow

@MainActor
final class AgentWriteHandlersTests: XCTestCase {
  func testActivityUpdateValidatesCategoryBeforeCreatingWriteRequest() {
    var resolvedCategory = false

    XCTAssertThrowsError(
      try AgentWriteHandlers.validatedActivityUpdate(
        ["record_id": 42, "title": "Renamed", "category": "Typo"],
        resolveCategoryName: { _ in
          resolvedCategory = true
          throw AgentWriteError(code: "not_found", message: "Unknown category")
        }
      )
    ) { error in
      XCTAssertEqual((error as? AgentWriteError)?.code, "not_found")
    }
    XCTAssertTrue(resolvedCategory)
  }

  func testActivityUpdateBuildsOneNormalizedRequest() throws {
    let request = try AgentWriteHandlers.validatedActivityUpdate(
      ["record_id": 42, "title": "  Renamed\n", "category": "Deep Work"],
      resolveCategoryName: { _ in "Deep Work" }
    )

    XCTAssertEqual(request.recordId, 42)
    XCTAssertEqual(request.title, "Renamed")
    XCTAssertEqual(request.category, "Deep Work")
    XCTAssertEqual(request.changeDescriptions, ["title", "category → Deep Work"])
  }

  func testActivityUpdateSupportsOneFieldAtATime() throws {
    let titleRequest = try AgentWriteHandlers.validatedActivityUpdate(
      ["record_id": 42, "title": "Renamed"],
      resolveCategoryName: { _ in
        XCTFail("Title-only update should not resolve a category")
        return ""
      }
    )
    let categoryRequest = try AgentWriteHandlers.validatedActivityUpdate(
      ["record_id": 42, "category": "Deep Work"],
      resolveCategoryName: { _ in "Deep Work" }
    )

    XCTAssertEqual(titleRequest.title, "Renamed")
    XCTAssertNil(titleRequest.category)
    XCTAssertNil(categoryRequest.title)
    XCTAssertEqual(categoryRequest.category, "Deep Work")
  }

  func testActivityUpdateRejectsEmptyChanges() {
    XCTAssertThrowsError(
      try AgentWriteHandlers.validatedActivityUpdate(
        ["record_id": 42, "title": " \n"],
        resolveCategoryName: { _ in "Deep Work" }
      )
    ) { error in
      XCTAssertEqual((error as? AgentWriteError)?.code, "invalid_argument")
    }
  }

  func testSummaryUpdateDefaultsToAppendingDetailedSummaryById() throws {
    let request = try AgentWriteHandlers.validatedActivitySummaryUpdate(
      ["record_id": 7, "text": "  Meeting notes\n"]
    )

    XCTAssertEqual(request.target, .recordId(7))
    XCTAssertEqual(request.field, .detailedSummary)
    XCTAssertEqual(request.mode, .append)
    XCTAssertEqual(request.text, "Meeting notes")
  }

  func testSummaryUpdateTargetsMomentInsteadOfId() throws {
    let request = try AgentWriteHandlers.validatedActivitySummaryUpdate(
      ["at": "2026-08-12T14:30:00Z", "text": "x", "field": "summary", "mode": "replace"]
    )

    XCTAssertEqual(request.target, .at(Date(timeIntervalSince1970: 1_786_545_000)))
    XCTAssertEqual(request.field, .summary)
    XCTAssertEqual(request.mode, .replace)
  }

  func testSummaryUpdateRejectsInvalidInput() {
    let invalid: [[String: Any]] = [
      ["text": "no target"],
      ["record_id": 1, "at": "2026-08-12T14:30:00Z", "text": "both targets"],
      ["at": "yesterday", "text": "bad time"],
      ["record_id": 1, "text": " \n"],
      ["record_id": 1, "text": "x", "mode": "prepend"],
      ["record_id": 1, "text": "x", "field": "title"],
      [
        "record_id": 1,
        "text": String(repeating: "a", count: AgentWriteHandlers.maxSummaryInputLength + 1),
      ],
    ]

    for arguments in invalid {
      XCTAssertThrowsError(try AgentWriteHandlers.validatedActivitySummaryUpdate(arguments)) {
        XCTAssertEqual(($0 as? AgentWriteError)?.code, "invalid_argument", "\(arguments)")
      }
    }
  }

  func testSummaryMergeAppendsSeparatedSectionOrReplaces() throws {
    XCTAssertEqual(
      try AgentWriteHandlers.mergedSummaryText(existing: "Coded.\n", text: "Notes", mode: .append),
      "Coded.\n\nNotes"
    )
    XCTAssertEqual(
      try AgentWriteHandlers.mergedSummaryText(existing: "  ", text: "Notes", mode: .append),
      "Notes"
    )
    XCTAssertEqual(
      try AgentWriteHandlers.mergedSummaryText(existing: "Coded.", text: "New", mode: .replace),
      "New"
    )
  }

  func testSummaryMergeRejectsOversizedResult() {
    let existing = String(repeating: "a", count: AgentWriteHandlers.maxSummaryFieldLength)

    XCTAssertThrowsError(
      try AgentWriteHandlers.mergedSummaryText(existing: existing, text: "more", mode: .append)
    ) { error in
      XCTAssertEqual((error as? AgentWriteError)?.code, "invalid_argument")
    }
  }

  func testGoalDayDefaultsToCurrentFourAMDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let beforeFourAM = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2026, month: 8, day: 12, hour: 3, minute: 30))
    )

    XCTAssertEqual(
      try AgentWriteHandlers.resolvedGoalDay([:], now: beforeFourAM),
      "2026-08-11"
    )
  }

  func testGoalDayUsesExplicitDate() throws {
    XCTAssertEqual(
      try AgentWriteHandlers.resolvedGoalDay(["date": " 2026-08-12 "]),
      "2026-08-12"
    )
  }
}
