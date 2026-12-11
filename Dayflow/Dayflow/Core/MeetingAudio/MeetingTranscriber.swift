//
//  MeetingTranscriber.swift
//  Dayflow
//
//  Turns a recorded chunk into a transcript, with the API engine or Apple's
//  Speech framework on the Mac only (`requiresOnDeviceRecognition`), then
//  deletes the audio whether or not that worked.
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

  init(store: MeetingTranscriptStore = .shared) {
    self.store = store
  }

  static var isOnDeviceRecognitionAvailable: Bool {
    guard let recognizer = makeRecognizer() else { return false }
    return recognizer.supportsOnDeviceRecognition
  }

  /// Transcribes every track of `chunk`, saves the merged transcript and
  /// deletes the audio, whether or not transcription worked.
  func process(_ chunk: MeetingAudioChunk, source: String?, sessionId: UUID? = nil) async {
    defer {
      for track in chunk.tracks {
        try? FileManager.default.removeItem(at: track.url)
      }
    }

    var bySpeaker: [MeetingSpeaker: [MeetingTranscriptSegment]] = [:]
    for track in chunk.tracks {
      do {
        let segments = try await Self.transcribe(
          url: track.url, startedAt: track.startedAt, speaker: track.speaker,
          engine: MeetingSpeechEngine.current())
        bySpeaker[track.speaker, default: []] += segments
      } catch {
        print("⚠️ [MeetingTranscriber] \(track.speaker.rawValue) track failed: \(error)")
      }
    }

    let segments = MeetingTranscriptMerge.interleave(
      me: bySpeaker[.me] ?? [], others: bySpeaker[.others] ?? [])
    guard !segments.isEmpty else { return }
    store.save(
      MeetingTranscript(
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
