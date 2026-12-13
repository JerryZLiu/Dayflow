//
//  MeetingSpeechToText.swift
//  Dayflow
//
//  Speech-to-text providers for meeting audio. On-device (Apple Speech) is
//  the default; the cloud option sends each recorded chunk to an
//  OpenAI-compatible `/audio/transcriptions` endpoint (OpenAI Whisper, a
//  LiteLLM gateway, Groq, a local whisper server, …).
//
//  The engine choice mirrors Anarlog's batch STT adapters
//  (crates/owhisper-client/src/adapter: a BatchSttAdapter per provider,
//  picked from settings). The request and response handling is ported from
//  crates/owhisper-client/src/adapter/openai/batch.rs
//  (build_transcription_options, build_multipart_form, transcription_url),
//  crates/owhisper-client/src/adapter/openai_compatible_batch.rs
//  (CompatibleResponse, convert_response) and
//  crates/openai-transcription/src/batch/request.rs (for_model,
//  multipart_text_fields). Copyright (c)
//  2023-present Fastrepl, Inc. Licensed under the MIT License; see
//  THIRD_PARTY_NOTICES.md.
//

import Foundation

enum MeetingSpeechProvider: String, CaseIterable, Identifiable, Sendable {
  /// Apple's on-device recognizer. Audio never leaves the Mac.
  case onDevice = "on_device"
  /// An OpenAI-compatible transcription API.
  case openAICompatible = "openai_compatible"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .onDevice: return String(localized: "On this Mac")
    case .openAICompatible: return String(localized: "OpenAI-compatible API (Whisper)")
    }
  }
}

enum MeetingSpeechPreferences {
  static let providerKey = "meetingSpeechProvider"
  static let useLLMEndpointKey = "meetingSpeechUsesLLMEndpoint"
  static let baseURLKey = "meetingSpeechBaseURL"
  static let modelKey = "meetingSpeechModel"
  static let keychainProvider = "meeting_speech_to_text"
  static let defaultModel = "whisper-1"

  /// The API engine unless the user picked on-device. Meeting capture as a
  /// whole stays off until the user turns it on.
  static func provider(in defaults: UserDefaults = .standard) -> MeetingSpeechProvider {
    defaults.string(forKey: providerKey).flatMap(MeetingSpeechProvider.init(rawValue:))
      ?? .openAICompatible
  }

  static func setProvider(_ provider: MeetingSpeechProvider, in defaults: UserDefaults = .standard)
  {
    defaults.set(provider.rawValue, forKey: providerKey)
    defaults.removeObject(forKey: unsupportedURLKey)
  }

  /// The transcription URL that answered 404/405, so later chunks go
  /// straight to on-device until the settings change.
  static let unsupportedURLKey = "meetingSpeechUnsupportedURL"

  static func unsupportedURL(in defaults: UserDefaults = .standard) -> String? {
    defaults.string(forKey: unsupportedURLKey)
  }

  static func markUnsupported(_ url: URL?, in defaults: UserDefaults = .standard) {
    if let url { defaults.set(url.absoluteString, forKey: unsupportedURLKey) }
    else { defaults.removeObject(forKey: unsupportedURLKey) }
  }

  /// Reuse the base URL and key of the OpenAI-compatible AI provider.
  static func usesLLMEndpoint(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: useLLMEndpointKey) as? Bool ?? true
  }

  static func baseURL(in defaults: UserDefaults = .standard) -> String {
    defaults.string(forKey: baseURLKey) ?? ""
  }

  static func model(in defaults: UserDefaults = .standard) -> String {
    let model = defaults.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (model?.isEmpty == false ? model : nil) ?? defaultModel
  }
}

struct MeetingSpeechEndpoint: Equatable, Sendable {
  let url: URL
  let model: String
  let apiKey: String?
}

enum MeetingSpeechConfigurationError: LocalizedError, Equatable {
  case missingBaseURL
  case invalidBaseURL

  var errorDescription: String? {
    switch self {
    case .missingBaseURL:
      return String(
        localized:
          "Cloud transcription needs a base URL. Set one in Settings, or set up the OpenAI-compatible AI provider."
      )
    case .invalidBaseURL:
      return String(localized: "The transcription base URL isn't a valid http(s) address.")
    }
  }
}

enum MeetingSpeechConfiguration {
  /// Where cloud transcription goes: its own base URL and key, or the
  /// OpenAI-compatible AI provider's.
  static func endpoint(
    usesLLMEndpoint: Bool, sttBaseURL: String, sttModel: String, sttKey: String?,
    llmConfiguration: OpenAICompatibleConfiguration?, llmKey: String?
  ) throws -> MeetingSpeechEndpoint {
    let base =
      (usesLLMEndpoint ? llmConfiguration?.baseURL ?? "" : sttBaseURL)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !base.isEmpty else { throw MeetingSpeechConfigurationError.missingBaseURL }
    guard let url = transcriptionURL(baseURL: base) else {
      throw MeetingSpeechConfigurationError.invalidBaseURL
    }
    let key = (usesLLMEndpoint ? llmKey : sttKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return MeetingSpeechEndpoint(
      url: url, model: sttModel, apiKey: key?.isEmpty == false ? key : nil)
  }

  static func current() throws -> MeetingSpeechEndpoint {
    try endpoint(
      usesLLMEndpoint: MeetingSpeechPreferences.usesLLMEndpoint(),
      sttBaseURL: MeetingSpeechPreferences.baseURL(),
      sttModel: MeetingSpeechPreferences.model(),
      sttKey: KeychainManager.shared.retrieve(for: MeetingSpeechPreferences.keychainProvider),
      llmConfiguration: OpenAICompatiblePreferences.load(),
      llmKey: KeychainManager.shared.retrieve(for: OpenAICompatiblePreferences.keychainProvider))
  }

  /// Appends `/audio/transcriptions` unless the URL already ends with it
  /// (Anarlog's `append_path_if_missing`).
  static func transcriptionURL(baseURL: String) -> URL? {
    guard var components = URLComponents(string: baseURL),
      let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
      components.host?.isEmpty == false
    else { return nil }
    let suffix = "/audio/transcriptions"
    var path = components.path
    while path.hasSuffix("/") { path.removeLast() }
    if !path.hasSuffix(suffix) { path += suffix }
    components.path = path
    return components.url
  }
}

enum OpenAITranscriptionRequest {
  /// Anarlog's `CreateTranscriptionOptions::for_model`: Whisper models get
  /// `verbose_json` with word timestamps; GPT-4o transcribe models only
  /// support `json` (text, no timestamps).
  static func textFields(model: String, language: String? = nil) -> [(String, String)] {
    let lowered = model.lowercased()
    let isGPTTranscribe = lowered.contains("gpt") && lowered.contains("transcribe")
    var fields = [("model", model)]
    if let language, !language.isEmpty { fields.append(("language", language)) }
    if isGPTTranscribe {
      fields.append(("response_format", "json"))
    } else {
      fields.append(("response_format", "verbose_json"))
      fields.append(("timestamp_granularities[]", "word"))
    }
    return fields
  }

  /// A `multipart/form-data` request with the file part first, then the text
  /// fields (Anarlog's `build_multipart_form`).
  static func make(
    endpoint: MeetingSpeechEndpoint, audio: Data, fileName: String, language: String? = nil,
    boundary: String = "dayflow-" + UUID().uuidString
  ) -> URLRequest {
    var request = URLRequest(url: endpoint.url, timeoutInterval: 300)
    request.httpMethod = "POST"
    request.setValue(
      "multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    if let key = endpoint.apiKey {
      request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    }

    var body = Data()
    body.append("--\(boundary)\r\n")
    body.append(
      "Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n")
    body.append("Content-Type: \(mimeType(for: fileName))\r\n\r\n")
    body.append(audio)
    body.append("\r\n")
    for (name, value) in textFields(model: endpoint.model, language: language) {
      body.append("--\(boundary)\r\n")
      body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
      body.append("\(value)\r\n")
    }
    body.append("--\(boundary)--\r\n")
    request.httpBody = body
    return request
  }

  static func mimeType(for fileName: String) -> String {
    switch (fileName as NSString).pathExtension.lowercased() {
    case "m4a", "mp4": return "audio/mp4"
    case "wav": return "audio/wav"
    case "mp3": return "audio/mpeg"
    case "webm": return "audio/webm"
    default: return "application/octet-stream"
    }
  }
}

enum OpenAITranscriptionResponse {
  private struct Payload: Decodable {
    let text: String?
    let words: [Word]?
    let segments: [Segment]?
  }

  private struct Word: Decodable {
    let word: String?
    let text: String?
    let start: Double?
    let end: Double?
  }

  private struct Segment: Decodable {
    let text: String?
    let start: Double?
    let end: Double?
    let words: [Word]?
  }

  /// Words with offsets from the start of the file. Uses top-level words,
  /// then each segment's words or the segment itself, then the plain text as
  /// one word at 0 (Anarlog's `convert_response`).
  static func words(from data: Data) throws -> [MeetingTranscriptMerge.RecognizedWord] {
    let payload = try JSONDecoder().decode(Payload.self, from: data)

    func recognized(_ word: Word) -> MeetingTranscriptMerge.RecognizedWord? {
      let text = (word.word ?? word.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      let start = word.start ?? 0
      return .init(text: text, offset: start, duration: max(0, (word.end ?? start) - start))
    }

    if let words = payload.words, !words.isEmpty {
      return words.compactMap(recognized)
    }
    if let segments = payload.segments, !segments.isEmpty {
      return segments.flatMap { segment -> [MeetingTranscriptMerge.RecognizedWord] in
        if let words = segment.words, !words.isEmpty { return words.compactMap(recognized) }
        return [Word(word: segment.text, text: nil, start: segment.start, end: segment.end)]
          .compactMap(recognized)
      }
    }
    let text = (payload.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? [] : [.init(text: text, offset: 0, duration: 0)]
  }
}

/// Which engine transcribes a chunk, and why on-device was used instead of
/// the API when it was.
enum MeetingSpeechEngine: Equatable, Sendable {
  case onDevice(fallback: FallbackReason?)
  case api(MeetingSpeechEndpoint)

  enum FallbackReason: Equatable, Sendable {
    /// No OpenAI-compatible base URL is configured.
    case noEndpoint
    /// The endpoint answered 404 or 405 to `/audio/transcriptions`.
    case endpointUnsupported
    case invalidEndpoint
  }

  static func select(
    provider: MeetingSpeechProvider,
    endpoint: () throws -> MeetingSpeechEndpoint,
    unsupportedURL: String?
  ) -> MeetingSpeechEngine {
    guard provider == .openAICompatible else { return .onDevice(fallback: nil) }
    do {
      let resolved = try endpoint()
      if resolved.url.absoluteString == unsupportedURL {
        return .onDevice(fallback: .endpointUnsupported)
      }
      return .api(resolved)
    } catch MeetingSpeechConfigurationError.missingBaseURL {
      return .onDevice(fallback: .noEndpoint)
    } catch {
      return .onDevice(fallback: .invalidEndpoint)
    }
  }

  static func current() -> MeetingSpeechEngine {
    select(
      provider: MeetingSpeechPreferences.provider(),
      endpoint: MeetingSpeechConfiguration.current,
      unsupportedURL: MeetingSpeechPreferences.unsupportedURL())
  }

  /// 404 and 405 mean the server has no transcription route: fall back to
  /// on-device rather than fail every chunk.
  static func shouldFallBack(after error: Error) -> Bool {
    guard let http = error as? OpenAITranscriptionClient.HTTPError else { return false }
    return http.status == 404 || http.status == 405
  }

  var fallbackMessage: String? {
    guard case .onDevice(let reason?) = self else { return nil }
    switch reason {
    case .noEndpoint:
      return String(
        localized:
          "No OpenAI-compatible endpoint is set up, so meetings are transcribed on this Mac.")
    case .endpointUnsupported:
      return String(
        localized:
          "The configured endpoint doesn't offer /audio/transcriptions, so meetings are transcribed on this Mac. Set a separate transcription URL to use the API."
      )
    case .invalidEndpoint:
      return String(
        localized: "The transcription URL isn't valid, so meetings are transcribed on this Mac.")
    }
  }
}

enum OpenAITranscriptionClient {
  static let maxAttempts = 3

  struct HTTPError: LocalizedError {
    let status: Int
    let body: String
    var errorDescription: String? { "Transcription API returned \(status): \(body.prefix(300))" }
  }

  static func transcribe(
    url fileURL: URL, endpoint: MeetingSpeechEndpoint, session: URLSession = .shared
  ) async throws -> [MeetingTranscriptMerge.RecognizedWord] {
    let audio = try Data(contentsOf: fileURL)
    let request = OpenAITranscriptionRequest.make(
      endpoint: endpoint, audio: audio, fileName: fileURL.lastPathComponent)

    var lastError: Error = URLError(.unknown)
    for attempt in 1...maxAttempts {
      try Task.checkCancellation()
      do {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
          throw HTTPError(status: status, body: String(data: data, encoding: .utf8) ?? "")
        }
        return try OpenAITranscriptionResponse.words(from: data)
      } catch {
        lastError = error
        guard attempt < maxAttempts, isWorthRetrying(error) else { throw error }
        try await Task.sleep(nanoseconds: UInt64(2 << (attempt - 1)) * 1_000_000_000)
      }
    }
    throw lastError
  }

  /// Network failures, 408, 429 and 5xx; a bad key or model won't fix itself.
  static func isWorthRetrying(_ error: Error) -> Bool {
    if let http = error as? HTTPError {
      return http.status == 408 || http.status == 429 || (500...599).contains(http.status)
    }
    let nsError = error as NSError
    return nsError.domain == NSURLErrorDomain
      && ![NSURLErrorCancelled, NSURLErrorBadURL, NSURLErrorUnsupportedURL].contains(nsError.code)
  }
}

extension Data {
  fileprivate mutating func append(_ string: String) {
    append(Data(string.utf8))
  }
}
