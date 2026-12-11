import XCTest

@testable import Dayflow

final class MeetingTranscriptTests: XCTestCase {
  private func seg(_ speaker: MeetingSpeaker, _ start: TimeInterval, _ text: String)
    -> MeetingTranscriptSegment
  {
    MeetingTranscriptSegment(speaker: speaker, start: start, text: text)
  }

  // MARK: Merging

  func testInterleaveOrdersBySpokenTimeAndJoinsSameSpeaker() {
    let merged = MeetingTranscriptMerge.interleave(
      me: [seg(.me, 100, "Hi all."), seg(.me, 130, "Sounds good.")],
      others: [seg(.others, 110, "Hey."), seg(.others, 115, "Let's ship Friday."), seg(.others, 140, " ")]
    )
    XCTAssertEqual(
      merged,
      [
        seg(.me, 100, "Hi all."),
        seg(.others, 110, "Hey. Let's ship Friday."),
        seg(.me, 130, "Sounds good."),
      ])
  }

  func testInterleaveTiePutsUserFirst() {
    let merged = MeetingTranscriptMerge.interleave(
      me: [seg(.me, 10, "A")], others: [seg(.others, 10, "B")])
    XCTAssertEqual(merged.map(\.speaker), [.me, .others])
  }

  func testPhrasesSplitOnPausesAndUseAbsoluteTimes() {
    let words: [MeetingTranscriptMerge.RecognizedWord] = [
      .init(text: "hello", offset: 0.0, duration: 0.4),
      .init(text: "there", offset: 0.5, duration: 0.4),
      .init(text: "next", offset: 3.0, duration: 0.3),
      .init(text: "topic", offset: 3.4, duration: 0.3),
    ]
    let phrases = MeetingTranscriptMerge.phrases(
      from: words, fileStartedAt: 1_000, speaker: .others)
    XCTAssertEqual(phrases, [seg(.others, 1_000, "hello there"), seg(.others, 1_003, "next topic")])
  }

  // MARK: Time windows

  func testOverlappingUsesHalfOpenWindows() {
    let before = MeetingTranscript(startTs: 0, endTs: 100, source: nil, segments: [])
    let touching = MeetingTranscript(startTs: 100, endTs: 200, source: nil, segments: [])
    let inside = MeetingTranscript(startTs: 150, endTs: 160, source: nil, segments: [])
    let after = MeetingTranscript(startTs: 200, endTs: 300, source: nil, segments: [])
    let picked = MeetingTranscriptMerge.overlapping(
      [after, inside, before, touching], windowStart: 100, windowEnd: 200)
    XCTAssertEqual(picked.map(\.startTs), [100, 150])
  }

  func testObservationsKeepOnlySpeechInWindowAndClampToBounds() {
    let transcript = MeetingTranscript(
      startTs: 900, endTs: 1_300, source: "Zoom",
      segments: [
        seg(.others, 950, "Too early."),
        seg(.me, 1_050, "Agenda first."),
        seg(.others, 1_100, "Budget is approved."),
        seg(.me, 1_250, "Too late."),
      ])
    let observations = MeetingTranscriptMerge.observations(
      from: [transcript], windowStart: 1_000, windowEnd: 1_400, bounds: 1_000...1_200, batchId: 7)

    XCTAssertEqual(observations.count, 1)
    let observation = observations[0]
    XCTAssertEqual(observation.startTs, 1_050)
    XCTAssertEqual(observation.endTs, 1_200)
    XCTAssertEqual(observation.batchId, 7)
    XCTAssertTrue(observation.observation.contains("call in Zoom"))
    XCTAssertTrue(observation.observation.hasSuffix("Me: Agenda first.\nOthers: Budget is approved."))
    XCTAssertFalse(observation.observation.contains("Too early"))
    XCTAssertFalse(observation.observation.contains("Too late"))
  }

  func testObservationsEmptyWhenNoSpeechInsideBounds() {
    let transcript = MeetingTranscript(
      startTs: 0, endTs: 600, source: nil, segments: [seg(.me, 10, "Hi")])
    XCTAssertTrue(
      MeetingTranscriptMerge.observations(
        from: [transcript], windowStart: 0, windowEnd: 600, bounds: 100...500, batchId: 1
      ).isEmpty)
  }

  // MARK: Prompt

  func testPromptSectionIsEmptyWithoutSpeechSoPromptIsUnchanged() {
    XCTAssertEqual(
      MeetingTranscriptPrompt.section(transcripts: [], windowStart: 0, windowEnd: 600), "")
  }

  func testPromptSectionListsSpeechAndSource() {
    let transcript = MeetingTranscript(
      startTs: 0, endTs: 600, source: "Microsoft Teams",
      segments: [seg(.me, 10, "Hello"), seg(.others, 20, "Hi")])
    let section = MeetingTranscriptPrompt.section(
      transcripts: [transcript], windowStart: 0, windowEnd: 600)
    XCTAssertTrue(section.contains("The call was in Microsoft Teams."))
    XCTAssertTrue(section.hasSuffix("=== MEETING TRANSCRIPT ===\nMe: Hello\nOthers: Hi"))
  }

  func testRenderKeepsMostRecentSpeechWhenTooLong() {
    let segments = (0..<10).map { seg($0 % 2 == 0 ? .me : .others, TimeInterval($0), "line \($0)") }
    let rendered = MeetingTranscriptMerge.render(segments, maxCharacters: 30)!
    XCTAssertTrue(rendered.hasPrefix("[earlier speech omitted]"))
    XCTAssertTrue(rendered.hasSuffix("Others: line 9"))
    XCTAssertFalse(rendered.contains("line 0"))
  }

  // MARK: Store

  func testStoreReadsByWindowAndKeepsOldTranscripts() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root)
    let old = MeetingTranscript(startTs: 100, endTs: 400, source: nil, segments: [seg(.me, 100, "a")])
    let new = MeetingTranscript(startTs: 1_000, endTs: 1_300, source: nil, segments: [seg(.me, 1_000, "b")])
    store.save(old)
    store.save(new)
    store.save(MeetingTranscript(startTs: 5, endTs: 6, source: nil, segments: []))

    XCTAssertEqual(store.transcripts(from: 0, to: 2_000), [old, new])
    XCTAssertEqual(store.transcripts(from: 1_200, to: 1_250), [new])

    try store.cleanupPartialRecordings()
    XCTAssertEqual(store.transcripts(from: 0, to: 2_000), [old, new])
  }
}

final class MeetingCallDetectorTests: XCTestCase {
  private func snapshot(
    _ bundle: String?, title: String? = nil, mic: Bool, at seconds: TimeInterval
  ) -> MeetingCallSnapshot {
    MeetingCallSnapshot(
      frontmostBundleID: bundle, frontmostWindowTitle: title, microphoneInUseByOthers: mic,
      now: Date(timeIntervalSince1970: seconds))
  }

  func testCallSourceRecognizesAppsAndBrowserTabs() {
    XCTAssertEqual(MeetingCallDetector.callSource(bundleID: "us.zoom.xos", windowTitle: nil), "Zoom")
    XCTAssertEqual(
      MeetingCallDetector.callSource(
        bundleID: "com.google.Chrome", windowTitle: "Meet - abc-defg-hij"), "Google Meet")
    XCTAssertNil(
      MeetingCallDetector.callSource(bundleID: "com.google.Chrome", windowTitle: "Inbox - Gmail"))
    XCTAssertNil(MeetingCallDetector.callSource(bundleID: "com.apple.dt.Xcode", windowTitle: nil))
  }

  func testNeedsBothMicrophoneAndCallAppToStart() {
    var detector = MeetingCallDetector()
    XCTAssertEqual(detector.update(snapshot("us.zoom.xos", mic: false, at: 0)), .idle)
    XCTAssertEqual(detector.update(snapshot("com.apple.dt.Xcode", mic: true, at: 5)), .idle)
    XCTAssertEqual(detector.update(snapshot("us.zoom.xos", mic: true, at: 10)), .start(source: "Zoom"))
    XCTAssertTrue(detector.isInCall)
  }

  func testCallSurvivesSwitchingAppsAndShortMicGaps() {
    var detector = MeetingCallDetector(endGrace: 30)
    _ = detector.update(snapshot("com.apple.FaceTime", mic: true, at: 0))
    XCTAssertEqual(detector.update(snapshot("com.apple.dt.Xcode", mic: true, at: 5)), .continueCall)
    XCTAssertEqual(detector.update(snapshot("com.apple.dt.Xcode", mic: false, at: 10)), .continueCall)
    XCTAssertEqual(detector.update(snapshot("com.apple.dt.Xcode", mic: true, at: 35)), .continueCall)
    XCTAssertEqual(detector.update(snapshot("com.apple.dt.Xcode", mic: false, at: 40)), .continueCall)
    XCTAssertEqual(detector.update(snapshot("com.apple.dt.Xcode", mic: false, at: 70)), .stop)
    XCTAssertFalse(detector.isInCall)
    XCTAssertEqual(detector.update(snapshot("com.apple.dt.Xcode", mic: false, at: 75)), .idle)
  }
}
