import XCTest

@testable import Dayflow

final class MeetingChatContextTests: XCTestCase {
  private let utc = TimeZone(identifier: "UTC")!
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar
  }
  // Wed 2026-03-11 10:00 UTC.
  private let base = 1_773_223_200
  private var now: Date { Date(timeIntervalSince1970: TimeInterval(base + 2 * 86_400)) }

  private func meeting(
    _ title: String, start: Int, source: String? = nil, summary: String = "",
    lines: [(String, String)] = []
  ) -> MeetingDigest {
    MeetingDigest(
      id: UUID(), startTs: start, endTs: start + 1800, source: source, title: title,
      notes: "", summary: summary,
      lines: lines.enumerated().map {
        MeetingDigest.Line(speaker: $0.element.0, start: TimeInterval(start + $0.offset * 10), text: $0.element.1)
      })
  }

  private lazy var budget = meeting(
    "Budget review", start: base, source: "Zoom", summary: "Cut travel.",
    lines: [("Others", "Dana owns the vendor contract.")])
  private lazy var atlas = meeting(
    "Atlas sync", start: base + 86_400, source: "Microsoft Teams",
    lines: [("Me", "Ship Atlas Friday.")])

  // MARK: Selection

  func testOrdinaryQuestionsNeverPickMeetings() {
    XCTAssertTrue(
      MeetingChatContext.select(
        query: "How long did I spend coding yesterday?", meetings: [budget, atlas], now: now,
        calendar: calendar
      ).isEmpty)
    // A transcript word alone is not enough without asking about a meeting.
    XCTAssertTrue(
      MeetingChatContext.select(
        query: "vendor contract", meetings: [budget, atlas], now: now, calendar: calendar
      ).isEmpty)
  }

  func testPicksByTitleOwnerAndApp() {
    XCTAssertEqual(
      MeetingChatContext.select(
        query: "What did we cover in Atlas?", meetings: [budget, atlas], now: now,
        calendar: calendar
      ).map(\.id), [atlas.id])
    XCTAssertEqual(
      MeetingChatContext.select(
        query: "Who owns the vendor contract from the meeting?", meetings: [budget, atlas],
        now: now, calendar: calendar
      ).map(\.id), [budget.id])
    XCTAssertEqual(
      MeetingChatContext.select(
        query: "Summarize my zoom call", meetings: [budget, atlas], now: now, calendar: calendar
      ).map(\.id), [budget.id])
  }

  func testDateWordsNarrowAndLatestMeetingFallback() {
    // "now" is Friday 10:00; Wednesday is two days back.
    XCTAssertEqual(
      MeetingChatContext.select(
        query: "What was decided in Wednesday's meeting?", meetings: [budget, atlas], now: now,
        calendar: calendar
      ).map(\.id), [budget.id])
    XCTAssertEqual(
      MeetingChatContext.select(
        query: "What was decided in my last meeting?", meetings: [budget, atlas], now: now,
        calendar: calendar
      ).map(\.id), [atlas.id])
    XCTAssertTrue(
      MeetingChatContext.select(
        query: "What was decided in today's meeting?", meetings: [budget, atlas], now: now,
        calendar: calendar
      ).isEmpty)

    let day = MeetingChatContext.dateRange(in: "the 2026-03-11 call", now: now, calendar: calendar)
    XCTAssertEqual(day?.start, Date(timeIntervalSince1970: TimeInterval(base - 6 * 3600)))
    XCTAssertEqual(day?.duration, 86_400)
  }

  // MARK: Rendering

  func testRenderIsBoundedAndCarriesIdsAndTimes() {
    let long = meeting(
      "Long call", start: base, summary: String(repeating: "s", count: 10_000),
      lines: (0..<2_000).map { ("Others", "Line \($0) " + String(repeating: "w", count: 40)) })
    let text = MeetingChatContext.render(
      [long, budget], alreadyShared: [atlas], maxCharacters: 8_000, timeZone: utc)

    XCTAssertLessThan(text.count, 8_000 + 2_500)
    XCTAssertTrue(text.contains("Meeting ID: \(long.id.uuidString)"))
    XCTAssertTrue(text.contains("Meeting ID: \(budget.id.uuidString)"))
    XCTAssertTrue(text.contains("Wed 2026-03-11 10:00–10:30"))
    XCTAssertTrue(text.contains("Line 0 "))
    XCTAssertTrue(text.contains("Line 1999 "))
    XCTAssertTrue(text.contains("lines from the middle omitted"))
    XCTAssertTrue(text.contains("[10:00] Others: Dana owns the vendor contract."))
    XCTAssertTrue(text.contains("Already attached earlier in this conversation: Atlas sync"))
    XCTAssertFalse(text.contains("Ship Atlas Friday."))
  }

  // MARK: Loading

  private func store() throws -> (MeetingTranscriptStore, URL) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("chat-meetings-\(UUID().uuidString)", isDirectory: true)
    let store = MeetingTranscriptStore(rootURL: root)
    let session = UUID()
    let start = Int(Date().timeIntervalSince1970) - 3_600
    store.save(
      MeetingTranscript(
        startTs: start, endTs: start + 600, source: "Zoom",
        segments: [
          MeetingTranscriptSegment(
            speaker: .others, start: TimeInterval(start + 5), text: "Kai owns the launch plan.")
        ],
        sessionId: session))
    store.save(MeetingRecord(id: session, title: "Launch planning", endTs: start + 600))
    return (store, root)
  }

  func testAttachmentIsOptInScopedAndDeduplicated() throws {
    let (store, root) = try store()
    defer { try? FileManager.default.removeItem(at: root) }

    XCTAssertNil(
      MeetingChatContext.attachment(
        for: "Who owns the launch plan from the meeting?", alreadyShared: [], isEnabled: false,
        store: store))
    XCTAssertNil(
      MeetingChatContext.attachment(
        for: "How much time did I spend in Xcode?", alreadyShared: [], isEnabled: true,
        store: store))

    let attachment = try XCTUnwrap(
      MeetingChatContext.attachment(
        for: "Who owns the launch plan?", alreadyShared: [], isEnabled: true, store: store))
    XCTAssertEqual(attachment.shared.map(\.title), ["Launch planning"])
    XCTAssertTrue(attachment.text.contains("Others: Kai owns the launch plan."))
    XCTAssertFalse(attachment.text.contains(root.path))

    let again = try XCTUnwrap(
      MeetingChatContext.attachment(
        for: "Who owns the launch plan?", alreadyShared: Set(attachment.shared.map(\.id)),
        isEnabled: true, store: store))
    XCTAssertTrue(again.shared.isEmpty)
    XCTAssertFalse(again.text.contains("Kai owns"))
  }
}
