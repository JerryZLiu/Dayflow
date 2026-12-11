import GRDB
import XCTest

@testable import Dayflow

final class MeetingInsightsTests: XCTestCase {
  private func seg(_ speaker: MeetingSpeaker, _ start: TimeInterval, _ text: String)
    -> MeetingTranscriptSegment
  {
    MeetingTranscriptSegment(speaker: speaker, start: start, text: text)
  }

  private func endpoint(_ url: String = "https://stt.example.com/v1/audio/transcriptions")
    -> MeetingSpeechEndpoint
  {
    MeetingSpeechEndpoint(url: URL(string: url)!, model: "whisper-1", apiKey: "test-key")
  }

  // MARK: Templates and prompt

  func testTemplatesHaveUniqueIdsAndSections() {
    let ids = MeetingTemplates.all.map(\.id)
    XCTAssertEqual(Set(ids).count, ids.count)
    XCTAssertFalse(MeetingTemplates.all.isEmpty)
    XCTAssertTrue(MeetingTemplates.all.allSatisfy { !$0.sections.isEmpty })
    XCTAssertNil(MeetingTemplates.template(id: nil))
  }

  func testOutputTemplateNumbersSectionsInOrder() {
    let template = MeetingTemplate(
      id: "t", title: "Standup", description: "Daily sync", category: "team",
      sections: [
        .init(title: "Decisions", description: "What was agreed"),
        .init(title: "Action Items", description: nil),
      ])
    let text = MeetingSummaryPrompt.outputTemplate(template)
    XCTAssertTrue(text.contains("Name: Standup"))
    XCTAssertTrue(text.contains("1. Decisions - What was agreed\n2. Action Items\n"))
    XCTAssertTrue(MeetingSummaryPrompt.outputTemplate(nil).contains("decide the sections"))
  }

  func testUserPromptMergesNotesAndSpeakerLabelledTranscript() {
    let input = MeetingSummaryPrompt.Input(
      title: "Roadmap", startedAt: Date(timeIntervalSince1970: 0),
      endedAt: Date(timeIntervalSince1970: 1800), notes: "  ship Friday  ",
      lines: [seg(.me, 0, "Can we ship?"), seg(.others, 5, "Yes, Friday.")],
      template: nil, language: "English", currentDate: Date(timeIntervalSince1970: 0))
    let prompt = MeetingSummaryPrompt.render(input)
    XCTAssertTrue(prompt.contains("Meeting: Roadmap"))
    XCTAssertTrue(prompt.contains("# Meeting Notes\n\nship Friday"))
    XCTAssertTrue(prompt.contains("Me: Can we ship?\nOthers: Yes, Friday."))
    let notesIndex = prompt.range(of: "# Meeting Notes")!.lowerBound
    let transcriptIndex = prompt.range(of: "# Transcript")!.lowerBound
    XCTAssertLessThan(notesIndex, transcriptIndex)

    var noNotes = input
    noNotes.notes = "   "
    XCTAssertFalse(MeetingSummaryPrompt.render(noNotes).contains("# Meeting Notes"))
  }

  func testLongTranscriptKeepsStartAndEnd() {
    let lines = (0..<200).map { seg(.others, TimeInterval($0), "line \($0)") }
    let text = MeetingSummaryPrompt.transcript(lines, maxCharacters: 200)
    XCTAssertTrue(text.hasPrefix("Others: line 0"))
    XCTAssertTrue(text.hasSuffix("Others: line 199"))
    XCTAssertTrue(text.contains("omitted"))
  }

  func testParseTitleAndCleanSummary() {
    XCTAssertEqual(MeetingSummaryPrompt.parseTitle("\"Q3 Planning\"\nextra"), "Q3 Planning")
    XCTAssertEqual(
      MeetingSummaryPrompt.cleanSummary("```markdown\n## Decisions\n- Ship\n```"),
      "## Decisions\n- Ship")
  }

  // MARK: Assembly

  func testAssemblyGroupsChunksBySessionAndAppliesRecords() {
    let session = UUID()
    let other = UUID()
    let chunks = [
      MeetingTranscript(
        startTs: 400, endTs: 700, source: nil, segments: [seg(.me, 400, "later")],
        sessionId: session),
      MeetingTranscript(
        startTs: 100, endTs: 400, source: "Zoom", segments: [seg(.others, 100, "first")],
        sessionId: session),
      MeetingTranscript(
        id: other, startTs: 1000, endTs: 1100, source: nil, segments: [], sessionId: nil),
    ]
    let record = MeetingRecord(id: session, title: "Sync", notes: "n", endTs: 700)
    let meetings = MeetingAssembly.meetings(from: chunks, records: [session: record])

    XCTAssertEqual(meetings.map(\.id), [other, session])
    let meeting = meetings[1]
    XCTAssertEqual(meeting.startTs, 100)
    XCTAssertEqual(meeting.endTs, 700)
    XCTAssertEqual(meeting.source, "Zoom")
    XCTAssertEqual(meeting.lines.map(\.text), ["first", "later"])
    XCTAssertEqual(meeting.record, record)
  }

  // MARK: Card linking

  func testOverlappingCardsNeedAMinuteAndSkipSystemCards() {
    let ids = MeetingCardLink.overlappingCardIds(
      meetingStart: 1000, meetingEnd: 2000,
      cards: [
        (id: 3, startTs: 1900, endTs: 3000, category: "Work"),
        (id: 1, startTs: 0, endTs: 1030, category: "Work"),
        (id: 2, startTs: 900, endTs: 1500, category: "Work"),
        (id: 4, startTs: 1000, endTs: 2000, category: "System"),
      ])
    XCTAssertEqual(ids, [2, 3])
  }

  func testLinkingIsIdempotentAndReplacesPreviousBlock() {
    let first = MeetingCardLink.block(title: "Sync", summary: "v1")
    let once = MeetingCardLink.merged(existing: "Coding.", previousBlock: nil, block: first)
    XCTAssertEqual(once, "Coding.\n\n" + first)
    XCTAssertEqual(MeetingCardLink.merged(existing: once, previousBlock: first, block: first), once)

    let second = MeetingCardLink.block(title: "Sync", summary: "v2")
    let replaced = MeetingCardLink.merged(existing: once, previousBlock: first, block: second)
    XCTAssertEqual(replaced, "Coding.\n\n" + second)
    XCTAssertEqual(MeetingCardLink.removed(existing: replaced, block: second), "Coding.")
  }

  private func meetingDatabase() throws -> DatabaseQueue {
    let queue = try DatabaseQueue()
    try queue.write { db in
      try db.execute(sql: """
        CREATE TABLE timeline_cards (
          id INTEGER PRIMARY KEY, start_ts INTEGER, end_ts INTEGER,
          category TEXT, detailed_summary TEXT, is_deleted INTEGER DEFAULT 0
        );
        INSERT INTO timeline_cards VALUES (1, 100, 700, 'Work', NULL, 0);
        INSERT INTO timeline_cards VALUES (2, 100, 700, 'Work', 'Coding.', 0);
        """)
    }
    return queue
  }

  private func storedMeeting(in store: MeetingTranscriptStore) -> Meeting {
    let id = UUID()
    let record = MeetingRecord(
      id: id, title: "Sync", summary: "Updated decisions", linkedCardIds: [1, 2],
      linkedText: "Previous meeting block", endTs: 400)
    store.save(record)
    store.save(
      MeetingTranscript(
        startTs: 100, endTs: 700, source: "Zoom", segments: [seg(.me, 100, "Hello")],
        sessionId: id))
    return MeetingAssembly.meetings(
      from: store.transcripts(from: 0, to: 1000), records: store.records())[0]
  }

  func testCardTextCompareAndSwapHandlesNullAndRejectsStaleOrDeletedRows() throws {
    let queue = try meetingDatabase()
    try queue.write { db in
      XCTAssertTrue(
        try StorageManager.updateTimelineCardText(
          cardId: 1, column: "detailed_summary", value: "Meeting", expected: "", in: db))
      XCTAssertFalse(
        try StorageManager.updateTimelineCardText(
          cardId: 1, column: "detailed_summary", value: "Stale", expected: "", in: db))
      try db.execute(sql: "UPDATE timeline_cards SET is_deleted = 1 WHERE id = 2")
      XCTAssertFalse(
        try StorageManager.updateTimelineCardText(
          cardId: 2, column: "detailed_summary", value: "Stale", expected: "Coding.", in: db))
      XCTAssertEqual(
        try String.fetchOne(db, sql: "SELECT detailed_summary FROM timeline_cards WHERE id = 1"),
        "Meeting")
    }
  }

  @MainActor
  func testFailedLinkRollsBackEveryCardAndRetainsMetadataForRetry() throws {
    let queue = try meetingDatabase()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root)
    let meeting = storedMeeting(in: store)
    let previous = try XCTUnwrap(meeting.record.linkedText)
    try queue.write { db in
      try db.execute(
        sql: "UPDATE timeline_cards SET detailed_summary = ?",
        arguments: ["Coding.\n\n" + previous])
    }
    let insights = MeetingInsights(
      store: store,
      updateCardLinks: { meeting, block in
        try queue.write { db in
          try StorageManager.updateMeetingCardLinks(meeting, block: block, in: db)
        }
      })
    insights.reload()

    // The first card updates before the second card fails; neither change may commit.
    for failure in ["IGNORE", "ABORT, 'synthetic write failure'"] {
      try queue.write { db in
        try db.execute(sql: """
          CREATE TRIGGER reject_link BEFORE UPDATE ON timeline_cards
          WHEN OLD.id = 2 BEGIN SELECT RAISE(\(failure)); END
          """)
      }
      insights.link(try XCTUnwrap(insights.meeting(id: meeting.id)))
      XCTAssertNotNil(insights.errors[meeting.id])
      XCTAssertEqual(store.record(id: meeting.id)?.linkedCardIds, [1, 2])
      XCTAssertEqual(store.record(id: meeting.id)?.linkedText, previous)
      try queue.read { db in
        XCTAssertEqual(
          try String.fetchAll(db, sql: "SELECT detailed_summary FROM timeline_cards ORDER BY id"),
          ["Coding.\n\n" + previous, "Coding.\n\n" + previous])
      }
      try queue.write { db in try db.execute(sql: "DROP TRIGGER reject_link") }
    }

    insights.link(try XCTUnwrap(insights.meeting(id: meeting.id)))
    insights.link(try XCTUnwrap(insights.meeting(id: meeting.id)))
    XCTAssertNil(insights.errors[meeting.id])
    let block = MeetingCardLink.block(title: "Sync", summary: "Updated decisions")
    XCTAssertEqual(store.record(id: meeting.id)?.linkedText, block)
    XCTAssertEqual(store.record(id: meeting.id)?.endTs, 700)
    try queue.read { db in
      XCTAssertEqual(
        try String.fetchAll(db, sql: "SELECT detailed_summary FROM timeline_cards ORDER BY id"),
        ["Coding.\n\n" + block, "Coding.\n\n" + block])
    }
  }

  @MainActor
  func testFailedUnlinkKeepsMeetingAndTranscriptsUntilSuccessfulRetry() throws {
    let queue = try meetingDatabase()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root)
    let meeting = storedMeeting(in: store)
    let previous = try XCTUnwrap(meeting.record.linkedText)
    try queue.write { db in
      try db.execute(
        sql: "UPDATE timeline_cards SET detailed_summary = ?",
        arguments: ["Other meeting.\n\n" + previous])
      try db.execute(sql: """
        CREATE TRIGGER reject_unlink BEFORE UPDATE ON timeline_cards
        WHEN OLD.id = 2 BEGIN SELECT RAISE(IGNORE); END
        """)
    }
    let insights = MeetingInsights(
      store: store,
      updateCardLinks: { meeting, block in
        try queue.write { db in
          try StorageManager.updateMeetingCardLinks(meeting, block: block, in: db)
        }
      })
    insights.reload()
    insights.delete(id: meeting.id)
    XCTAssertNotNil(insights.errors[meeting.id])
    XCTAssertEqual(store.record(id: meeting.id)?.linkedText, previous)
    XCTAssertEqual(store.transcripts(from: 0, to: 1000).count, 1)
    try queue.read { db in
      XCTAssertEqual(
        try String.fetchAll(db, sql: "SELECT detailed_summary FROM timeline_cards ORDER BY id"),
        ["Other meeting.\n\n" + previous, "Other meeting.\n\n" + previous])
    }

    try queue.write { db in try db.execute(sql: "DROP TRIGGER reject_unlink") }
    insights.delete(id: meeting.id)
    XCTAssertNil(insights.errors[meeting.id])
    XCTAssertNil(store.record(id: meeting.id))
    XCTAssertTrue(store.transcripts(from: 0, to: 1000).isEmpty)
    try queue.read { db in
      XCTAssertEqual(
        try String.fetchAll(db, sql: "SELECT detailed_summary FROM timeline_cards ORDER BY id"),
        ["Other meeting.", "Other meeting."])
    }
  }

  @MainActor
  func testEditingExtendedMeetingUpdatesRecordRetentionWindow() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root)
    let meeting = storedMeeting(in: store)
    let insights = MeetingInsights(store: store, updateCardLinks: { _, _ in [] })
    insights.reload()
    insights.updateNotes("User notes", for: meeting.id)
    store.prune(before: Date(timeIntervalSince1970: 500))
    XCTAssertEqual(store.record(id: meeting.id)?.notes, "User notes")
    XCTAssertEqual(store.record(id: meeting.id)?.endTs, 700)
    XCTAssertEqual(store.transcripts(from: 0, to: 1000).count, 1)
  }

  // MARK: Export

  func testMarkdownExportHasNotesSummaryAndTranscript() {
    let id = UUID()
    let meeting = Meeting(
      id: id, startTs: 0, endTs: 600, source: "Zoom",
      lines: [seg(.me, 0, "Hello"), seg(.others, 3, "Hi")],
      record: MeetingRecord(
        id: id, title: "Kickoff: Q3/Plan", notes: "Bring slides", summary: "## Decisions\n- Go",
        endTs: 600))
    let utc = TimeZone(identifier: "UTC")!
    let markdown = MeetingMarkdownExport.markdown(for: meeting, timeZone: utc)
    XCTAssertTrue(markdown.hasPrefix("# Kickoff: Q3/Plan\n\n- ID: `\(id.uuidString)`"))
    XCTAssertTrue(markdown.contains("- Started: 1970-01-01T00:00:00Z"))
    XCTAssertTrue(markdown.contains("- App: Zoom"))
    XCTAssertTrue(markdown.contains("## Notes\n\nBring slides"))
    XCTAssertTrue(markdown.contains("## Summary\n\n## Decisions\n- Go"))
    XCTAssertTrue(markdown.contains("## Transcript\n\nMe: Hello\n\nOthers: Hi\n"))
    XCTAssertEqual(
      MeetingMarkdownExport.fileName(for: meeting, timeZone: utc),
      "1970-01-01 0000 Kickoff  Q3 Plan.md")
  }

  // MARK: Speech to text

  func testTranscriptionURLAppendsPathOnce() {
    XCTAssertEqual(
      MeetingSpeechConfiguration.transcriptionURL(baseURL: "https://stt.example.com/v1/")?
        .absoluteString,
      "https://stt.example.com/v1/audio/transcriptions")
    XCTAssertEqual(
      MeetingSpeechConfiguration.transcriptionURL(
        baseURL: "https://stt.example.com/v1/audio/transcriptions")?.absoluteString,
      "https://stt.example.com/v1/audio/transcriptions")
    XCTAssertNil(MeetingSpeechConfiguration.transcriptionURL(baseURL: "ftp://stt.example.com"))
  }

  func testEndpointReusesLLMProviderOrSeparateOverride() throws {
    let llm = OpenAICompatibleConfiguration(
      preset: .custom, baseURL: "https://llm.example.com/v1", modelID: "chat-model")
    let shared = try MeetingSpeechConfiguration.endpoint(
      usesLLMEndpoint: true, sttBaseURL: "https://ignored.example.com", sttModel: "whisper-1",
      sttKey: "stt-key", llmConfiguration: llm, llmKey: "llm-key")
    XCTAssertEqual(shared.url.absoluteString, "https://llm.example.com/v1/audio/transcriptions")
    XCTAssertEqual(shared.apiKey, "llm-key")
    XCTAssertEqual(shared.model, "whisper-1")

    let separate = try MeetingSpeechConfiguration.endpoint(
      usesLLMEndpoint: false, sttBaseURL: "https://stt.example.com/v1", sttModel: "whisper-1",
      sttKey: " ", llmConfiguration: llm, llmKey: "llm-key")
    XCTAssertEqual(separate.url.host, "stt.example.com")
    XCTAssertNil(separate.apiKey)

    XCTAssertThrowsError(
      try MeetingSpeechConfiguration.endpoint(
        usesLLMEndpoint: true, sttBaseURL: "", sttModel: "whisper-1", sttKey: nil,
        llmConfiguration: nil, llmKey: nil)
    ) { XCTAssertEqual($0 as? MeetingSpeechConfigurationError, .missingBaseURL) }
  }

  func testMultipartRequestPutsFileFirstThenAnarlogFields() throws {
    let request = OpenAITranscriptionRequest.make(
      endpoint: endpoint(), audio: Data("AUDIO".utf8), fileName: "me.m4a", language: "en",
      boundary: "B")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=B")
    let body = try XCTUnwrap(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
    XCTAssertEqual(
      body,
      "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"me.m4a\"\r\n"
        + "Content-Type: audio/mp4\r\n\r\nAUDIO\r\n"
        + "--B\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n"
        + "--B\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nen\r\n"
        + "--B\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\nverbose_json\r\n"
        + "--B\r\nContent-Disposition: form-data; name=\"timestamp_granularities[]\"\r\n\r\nword\r\n"
        + "--B--\r\n")
  }

  func testGPTTranscribeModelsUsePlainJSON() {
    let fields = OpenAITranscriptionRequest.textFields(model: "gpt-4o-transcribe")
    XCTAssertTrue(fields.contains { $0 == ("response_format", "json") })
    XCTAssertFalse(fields.contains { $0.0 == "timestamp_granularities[]" })
  }

  func testResponseParsingPrefersWordsThenSegmentsThenText() throws {
    let words = try OpenAITranscriptionResponse.words(
      from: Data(
        #"{"text":"hi there","words":[{"word":"hi","start":0.5,"end":0.9},{"text":"there","start":1.0,"end":null}]}"#
          .utf8))
    XCTAssertEqual(
      words,
      [.init(text: "hi", offset: 0.5, duration: 0.4), .init(text: "there", offset: 1.0, duration: 0)])

    let segments = try OpenAITranscriptionResponse.words(
      from: Data(#"{"segments":[{"text":" Hello all ","start":2,"end":4}]}"#.utf8))
    XCTAssertEqual(segments, [.init(text: "Hello all", offset: 2, duration: 2)])

    let text = try OpenAITranscriptionResponse.words(from: Data(#"{"text":"Just text"}"#.utf8))
    XCTAssertEqual(text, [.init(text: "Just text", offset: 0, duration: 0)])

    XCTAssertEqual(try OpenAITranscriptionResponse.words(from: Data("{}".utf8)), [])
  }

  func testParsedWordsBecomeSpeakerLabelledSegments() throws {
    let words = try OpenAITranscriptionResponse.words(
      from: Data(#"{"words":[{"word":"Ship","start":0,"end":0.3},{"word":"Friday","start":0.4,"end":0.8}]}"#.utf8))
    let phrases = MeetingTranscriptMerge.phrases(
      from: words, fileStartedAt: 1000, speaker: .others)
    XCTAssertEqual(phrases.first?.speaker, .others)
    XCTAssertEqual(phrases.first?.start, 1000)
    XCTAssertEqual(phrases.map(\.text).joined(separator: " "), "Ship Friday")
  }

  // MARK: Engine selection and fallback

  func testEngineSelection() {
    let api = endpoint()
    XCTAssertEqual(
      MeetingSpeechEngine.select(provider: .onDevice, endpoint: { api }, unsupportedURL: nil),
      .onDevice(fallback: nil))
    XCTAssertEqual(
      MeetingSpeechEngine.select(provider: .openAICompatible, endpoint: { api }, unsupportedURL: nil),
      .api(api))
    XCTAssertEqual(
      MeetingSpeechEngine.select(
        provider: .openAICompatible,
        endpoint: { throw MeetingSpeechConfigurationError.missingBaseURL }, unsupportedURL: nil),
      .onDevice(fallback: .noEndpoint))
    XCTAssertEqual(
      MeetingSpeechEngine.select(
        provider: .openAICompatible, endpoint: { api },
        unsupportedURL: api.url.absoluteString),
      .onDevice(fallback: .endpointUnsupported))
    XCTAssertEqual(
      MeetingSpeechEngine.select(
        provider: .openAICompatible, endpoint: { api },
        unsupportedURL: "https://other.example.com/v1/audio/transcriptions"),
      .api(api))
  }

  func testOnlyMissingRouteFallsBackToOnDevice() {
    typealias HTTPError = OpenAITranscriptionClient.HTTPError
    XCTAssertTrue(MeetingSpeechEngine.shouldFallBack(after: HTTPError(status: 404, body: "")))
    XCTAssertTrue(MeetingSpeechEngine.shouldFallBack(after: HTTPError(status: 405, body: "")))
    XCTAssertFalse(MeetingSpeechEngine.shouldFallBack(after: HTTPError(status: 401, body: "")))
    XCTAssertFalse(MeetingSpeechEngine.shouldFallBack(after: HTTPError(status: 500, body: "")))
    XCTAssertFalse(MeetingSpeechEngine.shouldFallBack(after: URLError(.timedOut)))
  }

  func testAPIIsDefaultEngineOnceEnabled() {
    let defaults = UserDefaults(suiteName: "MeetingInsightsTests-\(UUID().uuidString)")!
    XCTAssertEqual(MeetingSpeechPreferences.provider(in: defaults), .openAICompatible)
    MeetingSpeechPreferences.markUnsupported(endpoint().url, in: defaults)
    MeetingSpeechPreferences.setProvider(.onDevice, in: defaults)
    XCTAssertEqual(MeetingSpeechPreferences.provider(in: defaults), .onDevice)
    XCTAssertNil(MeetingSpeechPreferences.unsupportedURL(in: defaults))
  }
}
