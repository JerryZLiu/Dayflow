//
//  MeetingTranscriber.swift
//  Dayflow
//
//  Turns a recorded chunk into a transcript, with the API engine or Apple's
//  Speech framework on the Mac only (`requiresOnDeviceRecognition`), then
//  retains audio with the meeting unless the user disables recording retention.
//

import Foundation
import Speech

enum MeetingTranscriberError: LocalizedError {
  case onDeviceRecognitionUnavailable

  var errorDescription: String? {
    switch self {
    case .onDeviceRecognitionUnavailable:
      return "On-device speech recognition isn't available for this Mac's language."
    }
  }
}

/// Transcribes one chunk at a time so a long call never runs several
/// recognizers at once.
actor MeetingTranscriber {
  static let shared = MeetingTranscriber()

  private let store: MeetingTranscriptStore
  private let keepsRecordings: @Sendable () -> Bool
  private let recognize: @Sendable (URL, Date, MeetingSpeaker) async throws
    -> [MeetingTranscriptSegment]

  init(
    store: MeetingTranscriptStore = .shared,
    keepsRecordings: @escaping @Sendable () -> Bool = { MeetingAudioPreferences.keepRecordings },
    recognize: @escaping @Sendable (URL, Date, MeetingSpeaker) async throws
      -> [MeetingTranscriptSegment] = { url, date, speaker in
        try await MeetingTranscriber.transcribe(
          url: url, startedAt: date, speaker: speaker, engine: MeetingSpeechEngine.current())
      }
  ) {
    self.store = store
    self.keepsRecordings = keepsRecordings
    self.recognize = recognize
  }

  static var isOnDeviceRecognitionAvailable: Bool {
    guard let recognizer = makeRecognizer() else { return false }
    return recognizer.supportsOnDeviceRecognition
  }

  func process(_ chunk: MeetingAudioChunk, source: String?, sessionId: UUID? = nil) async throws {
    if keepsRecordings() {
      let recording = try store.retain(chunk, meetingId: sessionId ?? UUID(), source: source)
      try await retranscribe(recording)
      return
    }
    defer {
      for track in chunk.tracks {
        do { try FileManager.default.removeItem(at: track.url) }
        catch { print("[MeetingTranscriber] Could not remove temporary track: \(error)") }
      }
    }
    try await transcribeChunk(chunk, id: UUID(), source: source, sessionId: sessionId)
  }

  /// A successful retry replaces the same chunk, rather than duplicating its transcript.
  func retranscribe(_ recording: MeetingRecording) async throws {
    try await transcribeChunk(
      store.chunk(for: recording), id: recording.id, source: recording.source,
      sessionId: recording.meetingId)
  }

  private func transcribeChunk(
    _ chunk: MeetingAudioChunk, id: UUID, source: String?, sessionId: UUID?
  ) async throws {
    var bySpeaker: [MeetingSpeaker: [MeetingTranscriptSegment]] = [:]
    for track in chunk.tracks {
      let segments = try await recognize(track.url, track.startedAt, track.speaker)
      bySpeaker[track.speaker, default: []] += segments
    }

    let segments = MeetingTranscriptMerge.interleave(
      me: bySpeaker[.me] ?? [], others: bySpeaker[.others] ?? [])
    try store.replaceTranscript(
      MeetingTranscript(
        id: id,
        startTs: Int(chunk.startedAt.timeIntervalSince1970),
        endTs: Int(chunk.endedAt.timeIntervalSince1970.rounded(.up)),
        source: source,
        segments: segments,
        sessionId: sessionId))
    AnalyticsService.shared.capture(
      "meeting_transcript_saved",
      [
        "duration_s": Int(chunk.endedAt.timeIntervalSince(chunk.startedAt)),
        "segments": segments.count,
      ])
  }

  private static func makeRecognizer() -> SFSpeechRecognizer? {
    SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer()
  }

  /// Mic and system audio are separate files, so each is sent on its own and
  /// keeps its Me/Others label.
  private static func transcribe(
    url: URL, startedAt: Date, speaker: MeetingSpeaker, engine: MeetingSpeechEngine
  ) async throws -> [MeetingTranscriptSegment] {
    guard case .api(let endpoint) = engine else {
      return try await transcribeOnDevice(url: url, startedAt: startedAt, speaker: speaker)
    }
    do {
      let words = try await OpenAITranscriptionClient.transcribe(url: url, endpoint: endpoint)
      return MeetingTranscriptMerge.phrases(
        from: words, fileStartedAt: startedAt.timeIntervalSince1970, speaker: speaker)
    } catch where MeetingSpeechEngine.shouldFallBack(after: error) {
      MeetingSpeechPreferences.markUnsupported(endpoint.url)
      return try await transcribeOnDevice(url: url, startedAt: startedAt, speaker: speaker)
    }
  }

  private static func transcribeOnDevice(url: URL, startedAt: Date, speaker: MeetingSpeaker)
    async throws -> [MeetingTranscriptSegment]
  {
    guard let recognizer = makeRecognizer(), recognizer.supportsOnDeviceRecognition else {
      throw MeetingTranscriberError.onDeviceRecognitionUnavailable
    }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = false
    request.addsPunctuation = true
    request.taskHint = .dictation

    let words: [MeetingTranscriptMerge.RecognizedWord] = try await withCheckedThrowingContinuation {
      continuation in
      let once = ResumeOnce()
      recognizer.recognitionTask(with: request) { result, error in
        if let result, result.isFinal {
          let words = result.bestTranscription.segments.map {
            MeetingTranscriptMerge.RecognizedWord(
              text: $0.substring, offset: $0.timestamp, duration: $0.duration)
          }
          once.run { continuation.resume(returning: words) }
        } else if let error {
          // "No speech detected" is an empty chunk, not a failure.
          let nsError = error as NSError
          if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110 {
            once.run { continuation.resume(returning: []) }
          } else {
            once.run { continuation.resume(throwing: error) }
          }
        }
      }
    }

    return MeetingTranscriptMerge.phrases(
      from: words, fileStartedAt: startedAt.timeIntervalSince1970, speaker: speaker)
  }
}

private final class ResumeOnce: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false

  func run(_ body: () -> Void) {
    lock.lock()
    let shouldRun = !done
    done = true
    lock.unlock()
    if shouldRun { body() }
  }
}
