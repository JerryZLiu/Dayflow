//
//  MeetingTranscriptStore.swift
//  Dayflow
//
//  Transcripts are plain JSON files next to the recordings, one per
//  transcribed chunk:
//
//    Application Support/Dayflow/meetings/<startTs>-<endTs>-<uuid>.json
//
//  The time window is in the file name so reads and pruning never have to
//  open files outside the window. Audio never lands here; it lives in a
//  temporary folder only until it has been transcribed.
//

import Foundation

final class MeetingTranscriptStore: @unchecked Sendable {
  static let shared = MeetingTranscriptStore(
    rootURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Dayflow/meetings", isDirectory: true))

  let rootURL: URL
  private let queue = DispatchQueue(label: "com.dayflow.meetings.store", qos: .utility)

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

  /// Deletes every transcript whose window ended before `cutoff`.
  func prune(before cutoff: Date) {
    let cutoffTs = Int(cutoff.timeIntervalSince1970)
    queue.sync {
      for (url, window) in files() where window.end < cutoffTs {
        try? FileManager.default.removeItem(at: url)
      }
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
