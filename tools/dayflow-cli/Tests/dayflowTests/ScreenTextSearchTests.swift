import SQLite3
import XCTest

@testable import dayflow

final class ScreenTextSearchTests: XCTestCase {
  private var path: String!
  private var db: Database!

  // 2026-03-11 10:00:00 UTC and onward.
  private let base: Int64 = 1_773_223_200

  override func setUpWithError() throws {
    path = NSTemporaryDirectory() + "screen-text-\(UUID().uuidString).sqlite"
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(path, &handle), SQLITE_OK)
    let schema = """
      CREATE TABLE timeline_cards (
        id INTEGER PRIMARY KEY, batch_id INTEGER, start_ts INTEGER, end_ts INTEGER,
        title TEXT NOT NULL, category TEXT NOT NULL, metadata TEXT,
        is_deleted INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE observations (
        id INTEGER PRIMARY KEY, batch_id INTEGER NOT NULL, start_ts INTEGER NOT NULL,
        end_ts INTEGER NOT NULL, observation TEXT NOT NULL);
      INSERT INTO timeline_cards VALUES
        (1, 10, \(base), \(base + 900), 'Fixing build', 'Work',
         '{"appSites":{"primary":"Xcode","secondary":"github.com"}}', 0),
        (2, 11, \(base + 900), \(base + 1800), 'Reading news', 'Distraction',
         '{"appSites":{"primary":"Safari"}}', 0),
        (3, 12, \(base + 1800), \(base + 2700), 'Deleted card', 'Work', 'not json', 1);
      INSERT INTO observations VALUES
        (100, 10, \(base + 60), \(base + 300), 'Xcode shows error: Undefined symbol _foo in Linker.'),
        (101, 11, \(base + 1000), \(base + 1200), 'Safari article about Linker errors and 100% uptime'),
        (102, 12, \(base + 1900), \(base + 2000), 'Secret linker text the user deleted'),
        (103, 10, \(base + 7200), \(base + 7300), 'Orphan linker text with no card');
      """
    XCTAssertEqual(sqlite3_exec(handle, schema, nil, nil, nil), SQLITE_OK)
    sqlite3_close(handle)
    db = try Database(path: path)
  }

  override func tearDown() {
    db = nil
    try? FileManager.default.removeItem(atPath: path)
  }

  func testMatchesLinkLiveCardsAndSkipDeletedOrUnlinkedText() throws {
    let matches = try searchScreenText(db: db, query: ScreenTextQuery(text: "linker"))
    XCTAssertEqual(matches.map(\.observationId), [101, 100])
    XCTAssertEqual(matches.map(\.cardId), [2, 1])
    XCTAssertEqual(matches.last?.cardTitle, "Fixing build")
  }

  func testFiltersByTimeCategoryAppAndLimit() throws {
    var query = ScreenTextQuery(text: "linker")
    query.to = Date(timeIntervalSince1970: TimeInterval(base + 900))
    XCTAssertEqual(try searchScreenText(db: db, query: query).map(\.observationId), [100])

    query = ScreenTextQuery(text: "linker")
    query.category = "distraction"
    XCTAssertEqual(try searchScreenText(db: db, query: query).map(\.observationId), [101])

    query = ScreenTextQuery(text: "linker")
    query.app = "github"
    XCTAssertEqual(try searchScreenText(db: db, query: query).map(\.observationId), [100])

    query = ScreenTextQuery(text: "linker")
    query.limit = 1
    XCTAssertEqual(try searchScreenText(db: db, query: query).map(\.observationId), [101])
  }

  func testLikeWildcardsMatchLiterally() throws {
    XCTAssertEqual(
      try searchScreenText(db: db, query: ScreenTextQuery(text: "100%")).map(\.observationId),
      [101])
    XCTAssertTrue(try searchScreenText(db: db, query: ScreenTextQuery(text: "_x")).isEmpty)
  }

  func testSnippetCentersOnMatchWithEllipses() {
    let text = String(repeating: "a ", count: 100) + "NEEDLE\n\nhere " + String(repeating: "b ", count: 100)
    let snippet = screenTextSnippet(text, matching: "needle", radius: 10)
    XCTAssertTrue(snippet.hasPrefix("…"))
    XCTAssertTrue(snippet.hasSuffix("…"))
    XCTAssertTrue(snippet.contains("NEEDLE here"))
    XCTAssertEqual(screenTextSnippet("short NEEDLE", matching: "needle"), "short NEEDLE")
  }

  func testArgumentParsing() throws {
    let query = try screenTextQuery(from: [
      "query": "x", "from": "2026-03-11", "to": "2026-03-11", "limit": 500,
    ])
    XCTAssertEqual(query.from, dayWindow(forKey: "2026-03-11")?.start)
    XCTAssertEqual(query.to, dayWindow(forKey: "2026-03-11")?.end)
    XCTAssertEqual(query.limit, ScreenTextQuery.maxLimit)
    XCTAssertNotNil(
      try screenTextQuery(from: ["query": "x", "from": "2026-03-11T10:00:00Z"]).from)
    XCTAssertThrowsError(try screenTextQuery(from: ["query": " "]))
    XCTAssertThrowsError(try screenTextQuery(from: ["query": "x", "from": "yesterday"]))
    XCTAssertThrowsError(
      try screenTextQuery(from: ["query": "x", "from": "2026-03-12", "to": "2026-03-11"]))
  }
}
