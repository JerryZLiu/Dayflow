//
//  MeetingTranscriptStore.swift
//  Dayflow
//
//  Transcripts are plain JSON files next to the recordings, one per
//  transcribed chunk:
//
//    Application Support/Dayflow/meetings/<startTs>-<endTs>-<uuid>.json
//
//  The time window is in the file name so reads never have to open files
//  outside the window. Recordings live under audio/<meeting id>/.
//  Meeting data stays until the user deletes the meeting.
//

import Foundation

final class MeetingTranscriptStore: @unchecked Sendable {
  static let shared = MeetingTranscriptStore(
    rootURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Dayflow/meetings", isDirectory: true))

  let rootURL: URL
  let queue = DispatchQueue(label: "com.dayflow.meetings.store", qos: .utility)

  init(rootURL: URL) {
    self.rootURL = rootURL
  }

  func save(_ transcript: MeetingTranscript) {
    guard !transcript.segments.isEmpty else { return }
    queue.sync {
      do {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(transcript)
        try data.write(to: fileURL(for: transcript), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      } catch {
        print("⚠️ [MeetingTranscriptStore] Could not save transcript: \(error)")
      }
    }
  }

  func replaceTranscript(_ transcript: MeetingTranscript) throws {
    try queue.sync {
      let url = fileURL(for: transcript)
      if transcript.segments.isEmpty {
        if FileManager.default.fileExists(atPath: url.path) {
          try FileManager.default.removeItem(at: url)
        }
      } else {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(transcript).write(
          to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      }
    }
  }

  /// Transcripts whose window overlaps `[start, end)`.
  func transcripts(from start: Int, to end: Int) -> [MeetingTranscript] {
    queue.sync {
      files().compactMap { url, window -> MeetingTranscript? in
        guard window.start < end, window.end > start,
          let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(MeetingTranscript.self, from: data)
      }
      .sorted { $0.startTs < $1.startTs }
    }
  }

  // MARK: Meeting records

  /// Titles, notes and summaries, one file per meeting:
  /// `meetings/records/<meeting id>.json`.
  var recordsURL: URL { rootURL.appendingPathComponent("records", isDirectory: true) }

  func records() -> [UUID: MeetingRecord] {
    queue.sync {
      Dictionary(recordFiles().map { ($0.1.id, $0.1) }, uniquingKeysWith: { first, _ in first })
    }
  }

  func record(id: UUID) -> MeetingRecord? {
    queue.sync {
      guard let data = try? Data(contentsOf: recordURL(id: id)) else { return nil }
      return try? JSONDecoder().decode(MeetingRecord.self, from: data)
    }
  }

  func save(_ record: MeetingRecord) {
    queue.sync {
      do {
        try FileManager.default.createDirectory(at: recordsURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(record)
        try data.write(to: recordURL(id: record.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      } catch {
        print("⚠️ [MeetingTranscriptStore] Could not save meeting: \(error)")
      }
    }
  }

  /// Called only after the meeting's timeline text has been safely unlinked.
  func deleteMeeting(id: UUID, transcriptIds: [UUID]) throws {
    try queue.sync {
      let manager = FileManager.default
      let audio = audioDirectory(id: id)
      if manager.fileExists(atPath: audio.path) { try manager.removeItem(at: audio) }
      let ids = Set(transcriptIds.map(\.uuidString))
      if manager.fileExists(atPath: rootURL.path) {
        for url in try manager.contentsOfDirectory(
          at: rootURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        where ids.contains(where: { url.lastPathComponent.hasSuffix("-\($0).json") }) {
          try manager.removeItem(at: url)
        }
      }
      let record = recordURL(id: id)
      if manager.fileExists(atPath: record.path) { try manager.removeItem(at: record) }
    }
  }

  private func recordURL(id: UUID) -> URL {
    recordsURL.appendingPathComponent("\(id.uuidString).json")
  }

  private func recordFiles() -> [(URL, MeetingRecord)] {
    let urls =
      (try? FileManager.default.contentsOfDirectory(
        at: recordsURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    return urls.compactMap { url in
      guard url.pathExtension == "json", let data = try? Data(contentsOf: url),
        let record = try? JSONDecoder().decode(MeetingRecord.self, from: data)
      else { return nil }
      return (url, record)
    }
  }

  func deleteAll() {
    queue.sync {
      try? FileManager.default.removeItem(at: rootURL)
    }
  }

  private func fileURL(for transcript: MeetingTranscript) -> URL {
    rootURL.appendingPathComponent(
      "\(transcript.startTs)-\(transcript.endTs)-\(transcript.id.uuidString).json")
  }

  private func files() -> [(URL, (start: Int, end: Int))] {
    let urls =
      (try? FileManager.default.contentsOfDirectory(
        at: rootURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    return urls.compactMap { url in
      guard url.pathExtension == "json",
        let window = Self.window(fromFileName: url.deletingPathExtension().lastPathComponent)
      else { return nil }
      return (url, window)
    }
  }

  static func window(fromFileName name: String) -> (start: Int, end: Int)? {
    let parts = name.split(separator: "-", maxSplits: 2)
    guard parts.count == 3, let start = Int(parts[0]), let end = Int(parts[1]) else { return nil }
    return (start, end)
  }
}
