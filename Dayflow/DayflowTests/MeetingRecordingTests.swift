import AVFoundation
import XCTest

@testable import Dayflow

final class MeetingRecordingTests: XCTestCase {
  private func fixture(root: URL) throws -> MeetingAudioChunk {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let url = root.appendingPathComponent(UUID().uuidString + ".m4a")
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3_200))
    buffer.frameLength = 3_200
    let samples = try XCTUnwrap(buffer.floatChannelData)[0]
    for i in 0..<3_200 { samples[i] = 0 }
    do {
      let file = try AVAudioFile(
        forWriting: url,
        settings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000,
          AVNumberOfChannelsKey: 1,
        ])
      try file.write(from: buffer)
    }
    return MeetingAudioChunk(
      startedAt: Date(timeIntervalSince1970: 100), endedAt: Date(timeIntervalSince1970: 200),
      tracks: [.init(speaker: .me, url: url, startedAt: Date(timeIntervalSince1970: 101))])
  }

  func testRetentionDefaultsOnWithoutEnablingCapture() {
    let name = UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    XCTAssertTrue(MeetingAudioPreferences.keepsRecordings(in: defaults))
    XCTAssertFalse(defaults.bool(forKey: MeetingAudioPreferences.enabledKey))
    defaults.set(false, forKey: MeetingAudioPreferences.keepRecordingsKey)
    XCTAssertFalse(MeetingAudioPreferences.keepsRecordings(in: defaults))
  }

  @MainActor
  func testFailedTranscriptionKeepsPlayableAudioAndRetryReplacesSameChunk() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root.appendingPathComponent("meetings"))
    let chunk = try fixture(root: root)
    let id = UUID()
    let failing = MeetingTranscriber(store: store, keepsRecordings: { true }) { _, _, _ in
      throw CocoaError(.fileReadUnknown)
    }
    do {
      try await failing.process(chunk, source: "Zoom", sessionId: id)
      XCTFail("Expected synthetic transcription failure")
    } catch {}
    let recording = try XCTUnwrap(store.recordings(id: id).first)
    let kept = try XCTUnwrap(store.chunk(for: recording).tracks.first)
    XCTAssertGreaterThan(try AVAudioFile(forReading: kept.url).length, 0)
    XCTAssertGreaterThan(try store.audioSize(id: id), 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: chunk.tracks[0].url.path))

    let insights = MeetingInsights(store: store, updateCardLinks: { _, _ in [] })
    insights.reload()
    XCTAssertEqual(insights.meetings.count, 1)
    XCTAssertEqual(insights.meeting(id: id)?.startTs, 100)
    XCTAssertTrue(insights.meeting(id: id)?.lines.isEmpty == true)

    // Retranscription must retain already-kept audio, even with the setting now off.
    let success = MeetingTranscriber(store: store, keepsRecordings: { false }) { _, date, speaker in
      [.init(speaker: speaker, start: date.timeIntervalSince1970, text: "Synthetic speech")]
    }
    try await success.retranscribe(recording)
    try await success.retranscribe(recording)
    XCTAssertEqual(store.transcripts(from: 0, to: 300).count, 1)
    XCTAssertEqual(store.transcripts(from: 0, to: 300).first?.id, recording.id)
    XCTAssertTrue(FileManager.default.fileExists(atPath: kept.url.path))
    do {
      try await failing.retranscribe(recording)
      XCTFail("Expected synthetic retry failure")
    } catch {}
    XCTAssertEqual(store.transcripts(from: 0, to: 300).first?.segments.first?.text, "Synthetic speech")
    XCTAssertTrue(FileManager.default.fileExists(atPath: kept.url.path))
  }

  func testTwoTrackArchivePreservesOffsetsAndReportsExactSize() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root.appendingPathComponent("meetings"))
    let mic = try fixture(root: root)
    let system = try fixture(root: root)
    let expectedSize = try [mic, system].reduce(Int64(0)) { size, chunk in
      let values = try chunk.tracks[0].url.resourceValues(forKeys: [.fileSizeKey])
      return size + Int64(try XCTUnwrap(values.fileSize))
    }
    let chunk = MeetingAudioChunk(
      startedAt: mic.startedAt, endedAt: mic.endedAt,
      tracks: [
        mic.tracks[0],
        .init(speaker: .others, url: system.tracks[0].url, startedAt: mic.startedAt.addingTimeInterval(3)),
      ])
    let recording = try store.retain(chunk, meetingId: UUID(), source: "Zoom")
    let retained = store.chunk(for: recording)
    XCTAssertEqual(retained.tracks.map(\.speaker), [.me, .others])
    XCTAssertEqual(retained.tracks.map(\.startedAt), chunk.tracks.map(\.startedAt))
    XCTAssertEqual(try store.audioSize(id: recording.meetingId), expectedSize)
    XCTAssertEqual(try store.recordings(id: recording.meetingId), [recording])
  }

  func testSettingOffDeletesNewAudioAfterSuccessAndFailure() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root.appendingPathComponent("meetings"))
    for shouldFail in [false, true] {
      let chunk = try fixture(root: root)
      let transcriber = MeetingTranscriber(store: store, keepsRecordings: { false }) {
        _, date, speaker in
        if shouldFail { throw CocoaError(.fileReadUnknown) }
        return [.init(speaker: speaker, start: date.timeIntervalSince1970, text: "Synthetic")]
      }
      do {
        try await transcriber.process(chunk, source: nil)
        XCTAssertFalse(shouldFail)
      } catch { XCTAssertTrue(shouldFail) }
      XCTAssertFalse(FileManager.default.fileExists(atPath: chunk.tracks[0].url.path))
    }
    XCTAssertTrue(try store.recordings().isEmpty)
    XCTAssertEqual(store.transcripts(from: 0, to: 300).count, 1)
  }

  func testStartupCleanupOnlyRemovesPartialChunksAndKeepsOldMeetingData() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root.appendingPathComponent("meetings"))
    let id = UUID()
    let recording = try store.retain(try fixture(root: root), meetingId: id, source: nil)
    store.save(MeetingRecord(id: id, notes: "Keep notes", endTs: 200))
    store.save(
      MeetingTranscript(
        id: recording.id, startTs: 100, endTs: 200, source: nil,
        segments: [.init(speaker: .me, start: 101, text: "Old transcript")], sessionId: id))
    let partial = store.audioDirectory(id: id)
      .appendingPathComponent(UUID().uuidString + ".partial", isDirectory: true)
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
    try Data([0]).write(to: partial.appendingPathComponent("me.m4a"))
    try store.cleanupPartialRecordings()
    XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    XCTAssertEqual(try store.recordings(), [recording])
    XCTAssertEqual(store.record(id: id)?.notes, "Keep notes")
    XCTAssertEqual(store.transcripts(from: 0, to: 300).count, 1)
    XCTAssertGreaterThan(try store.audioSize(id: id), 0)
  }

  @MainActor
  func testMeetingDeletionKeepsAudioUntilCardUnlinkSucceeds() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MeetingTranscriptStore(rootURL: root.appendingPathComponent("meetings"))
    let id = UUID()
    let recording = try store.retain(try fixture(root: root), meetingId: id, source: nil)
    store.save(
      MeetingRecord(id: id, notes: "Notes", linkedCardIds: [1], linkedText: "Block", endTs: 200))
    store.save(
      MeetingTranscript(
        id: recording.id, startTs: 100, endTs: 200, source: nil,
        segments: [.init(speaker: .me, start: 101, text: "Transcript")], sessionId: id))
    let blocked = MeetingInsights(store: store, updateCardLinks: { _, _ in
      throw MeetingInsightsError.cardLinkConflict(1)
    })
    blocked.reload()
    blocked.delete(id: id)
    XCTAssertNotNil(blocked.errors[id])
    XCTAssertGreaterThan(try store.audioSize(id: id), 0)
    XCTAssertNotNil(store.record(id: id))
    XCTAssertEqual(store.transcripts(from: 0, to: 300).count, 1)

    let success = MeetingInsights(store: store, updateCardLinks: { _, _ in [] })
    success.reload()
    success.delete(id: id)
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioDirectory(id: id).path))
    XCTAssertNil(store.record(id: id))
    XCTAssertTrue(store.transcripts(from: 0, to: 300).isEmpty)
  }
}
