import XCTest

@testable import dayflow

final class MeetingsTests: XCTestCase {
  private var root: URL!
  // 2026-03-11 10:00:00 UTC.
  private let base = 1_773_223_200
  private let budgetId = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
  private let standupId = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("meetings-\(UUID().uuidString)", isDirectory: true)
    let records = root.appendingPathComponent("records", isDirectory: true)
    try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)

    // Budget review: two chunks of one Zoom session, mic and call audio interleaved.
    try writeChunk(
      start: base, end: base + 600, source: "Zoom", session: budgetId,
      segments: [
        ("others", base + 10, "Welcome to the budget review."),
        ("me", base + 20, "Thanks."),
        ("me", base + 25, "Let's start."),
      ])
    try writeChunk(
      start: base + 600, end: base + 1200, source: "Zoom", session: budgetId,
      segments: [("others", base + 700, "Decision: Dana owns the vendor contract.")])
    try write(
      ["id": budgetId.uuidString, "title": "Budget review", "titleEditedByUser": true,
       "notes": "Ask about Q3", "summary": "Agreed to cut travel.", "linkedCardIds": [Int](),
       "endTs": base + 1200],
      to: records.appendingPathComponent("\(budgetId.uuidString).json"))

    // A manual recording a day later, without a record.
    try writeChunk(
      start: base + 86_400, end: base + 87_000, source: nil, session: standupId,
      segments: [("me", base + 86_410, "Standup: shipping the parser today.")])
    // A file that isn't a transcript must be ignored.
    try Data("not json".utf8).write(to: root.appendingPathComponent("1-2-junk.json"))
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
    unsetenv("DAYFLOW_MEETINGS_DIR")
  }

  private func writeChunk(
    start: Int, end: Int, source: String?, session: UUID,
    segments: [(String, Int, String)]
  ) throws {
    let id = UUID()
    var object: [String: Any] = [
      "id": id.uuidString, "startTs": start, "endTs": end, "sessionId": session.uuidString,
      "segments": segments.map { ["speaker": $0.0, "start": Double($0.1), "text": $0.2] },
    ]
    if let source { object["source"] = source }
    try write(object, to: root.appendingPathComponent("\(start)-\(end)-\(id.uuidString).json"))
  }

  private func write(_ object: [String: Any], to url: URL) throws {
    try JSONSerialization.data(withJSONObject: object).write(to: url)
  }

  private func meetings() -> [MeetingDigest] { MeetingFiles(rootURL: root).meetings() }

  func testAssemblesSessionsInSpokenOrderWithRecords() {
    let all = meetings()
    XCTAssertEqual(all.map(\.id), [standupId, budgetId])
    let budget = all[1]
    XCTAssertEqual(budget.title, "Budget review")
    XCTAssertEqual(budget.source, "Zoom")
    XCTAssertEqual(budget.startTs, base)
    XCTAssertEqual(budget.endTs, base + 1200)
    XCTAssertEqual(budget.lines.map(\.speaker), ["Others", "Me", "Others"])
    XCTAssertEqual(budget.lines[1].text, "Thanks. Let's start.")
    XCTAssertEqual(all[0].title, "Meeting")
  }

  func testSearchRanksTitleOverTranscriptAndFiltersByTime() {
    let all = meetings()
    XCTAssertEqual(MeetingQuery.search(all, MeetingSearch(text: "budget")).map(\.id), [budgetId])
    XCTAssertEqual(MeetingQuery.search(all, MeetingSearch(text: "zoom")).map(\.id), [budgetId])
    XCTAssertEqual(
      MeetingQuery.search(all, MeetingSearch(text: "who owns the vendor contract")).map(\.id),
      [budgetId])
    XCTAssertEqual(MeetingQuery.search(all, MeetingSearch(text: "parser")).map(\.id), [standupId])
    XCTAssertTrue(MeetingQuery.search(all, MeetingSearch(text: "kubernetes")).isEmpty)

    var search = MeetingSearch()
    search.from = Date(timeIntervalSince1970: TimeInterval(base + 3600))
    XCTAssertEqual(MeetingQuery.search(all, search).map(\.id), [standupId])
    search = MeetingSearch()
    search.limit = 1
    XCTAssertEqual(MeetingQuery.search(all, search).map(\.id), [standupId])
  }

  func testBoundedTranscriptKeepsOpeningAndClosing() {
    let lines = (0..<10).map {
      MeetingDigest.Line(speaker: "Me", start: TimeInterval($0), text: String(repeating: "x", count: 16))
    }
    // Each line costs 2 + 2 + 16 + 1 = 21 characters.
    let bounded = MeetingQuery.bounded(lines, maxCharacters: 21 * 4)
    XCTAssertEqual(bounded.head.map(\.start), [0, 1])
    XCTAssertEqual(bounded.tail.map(\.start), [8, 9])
    XCTAssertEqual(bounded.omittedLines, 6)
    XCTAssertFalse(MeetingQuery.bounded(lines, maxCharacters: 1000).truncated)

    let single = MeetingQuery.bounded(
      [MeetingDigest.Line(speaker: "Me", start: 0, text: String(repeating: "y", count: 500))],
      maxCharacters: 50)
    XCTAssertLessThanOrEqual(single.head.first?.text.count ?? 0, 50)
  }

  func testDetailIsBoundedAndHasNoAudioOrPaths() throws {
    let budget = try XCTUnwrap(meetings().first { $0.id == budgetId })
    let detail = meetingDetail(budget, maxTranscriptCharacters: 45)
    let lines = try XCTUnwrap(detail["transcript"] as? [[String: Any]])
    XCTAssertEqual(lines.first?["line"] as? Int, 1)
    XCTAssertEqual(detail["transcript_truncated"] as? Bool, true)
    XCTAssertNotNil(detail["omitted_lines"])
    XCTAssertEqual(detail["summary"] as? String, "Agreed to cut travel.")

    let text = String(
      data: try JSONSerialization.data(withJSONObject: detail), encoding: .utf8) ?? ""
    XCTAssertFalse(text.contains(root.path))
    XCTAssertFalse(text.contains(".json"))
    XCTAssertFalse(text.lowercased().contains("audio_"))
  }

  func testArgumentParsing() throws {
    let search = try meetingSearch(from: ["query": "x", "from": "2026-03-11", "limit": 500])
    XCTAssertEqual(search.limit, MeetingSearch.maxLimit)
    XCTAssertEqual(search.from, dayWindow(forKey: "2026-03-11")?.start)
    XCTAssertNil(try meetingSearch(from: ["query": "  "]).text)
    XCTAssertThrowsError(try meetingSearch(from: ["limit": 0]))
    XCTAssertThrowsError(try meetingSearch(from: ["from": "2026-03-12", "to": "2026-03-11"]))

    XCTAssertEqual(
      try meetingDetailRequest(from: [
        "meeting_id": budgetId.uuidString, "max_transcript_chars": 10_000_000,
      ]).maxTranscriptCharacters, meetingTranscriptMaxCharacters)
    XCTAssertThrowsError(try meetingDetailRequest(from: ["meeting_id": "nope"]))
  }

  func testToolsAreReadOnlyAndDispatch() throws {
    let tools = toolDefinitions().filter {
      ["list_meetings", "get_meeting"].contains($0["name"] as? String)
    }
    XCTAssertEqual(tools.count, 2)
    for tool in tools {
      let annotations = try XCTUnwrap(tool["annotations"] as? [String: Any])
      XCTAssertEqual(annotations["readOnlyHint"] as? Bool, true)
    }

    setenv("DAYFLOW_MEETINGS_DIR", root.path, 1)
    let list = callTool(name: "list_meetings", arguments: ["query": "budget"])
    XCTAssertNil(list["isError"])
    let listed = try XCTUnwrap(
      (list["structuredContent"] as? [String: Any])?["meetings"] as? [[String: Any]])
    XCTAssertEqual(listed.map { $0["meeting_id"] as? String }, [budgetId.uuidString])
    XCTAssertEqual(listed.first?["app"] as? String, "Zoom")

    let detail = callTool(name: "get_meeting", arguments: ["meeting_id": budgetId.uuidString])
    XCTAssertEqual(
      (detail["structuredContent"] as? [String: Any])?["title"] as? String, "Budget review")

    let missing = callTool(name: "get_meeting", arguments: ["meeting_id": UUID().uuidString])
    XCTAssertEqual(missing["isError"] as? Bool, true)
    XCTAssertEqual(missing["_telemetry_failure_category"] as? String, "not_found")
  }
}
