//
//  MeetingRecording.swift
//  Dayflow
//
//  Local recording ownership and deletion adapt Anarlog's community
//  session_audio_ops.rs and session_purge.rs (crates/db-app/src).
//  Copyright (c) 2023-present Fastrepl, Inc.
//  Licensed under the MIT License; see THIRD_PARTY_NOTICES.md.
//

import Foundation

struct MeetingRecording: Codable, Equatable, Identifiable, Sendable {
  struct Track: Codable, Equatable, Sendable {
    let speaker: MeetingSpeaker
    let startedAt: Date
  }

  let id: UUID
  let meetingId: UUID
  let startedAt: Date
  let endedAt: Date
  let source: String?
  let tracks: [Track]
}

extension MeetingTranscriptStore {
  var audioURL: URL { rootURL.appendingPathComponent("audio", isDirectory: true) }

  func audioDirectory(id: UUID) -> URL {
    audioURL.appendingPathComponent(id.uuidString, isDirectory: true)
  }

  private func directory(for recording: MeetingRecording) -> URL {
    audioDirectory(id: recording.meetingId)
      .appendingPathComponent(recording.id.uuidString, isDirectory: true)
  }

  func chunk(for recording: MeetingRecording) -> MeetingAudioChunk {
    MeetingAudioChunk(
      startedAt: recording.startedAt, endedAt: recording.endedAt,
      tracks: recording.tracks.map {
        .init(
          speaker: $0.speaker,
          url: directory(for: recording).appendingPathComponent("\($0.speaker.rawValue).m4a"),
          startedAt: $0.startedAt)
      })
  }

  /// Publish the audio and its timing manifest together, before attempting transcription.
  /// Completed recordings never enter the temporary-chunk cleanup path.
  func retain(_ chunk: MeetingAudioChunk, meetingId: UUID, source: String?) throws
    -> MeetingRecording
  {
    try queue.sync {
      let recording = MeetingRecording(
        id: UUID(), meetingId: meetingId, startedAt: chunk.startedAt, endedAt: chunk.endedAt,
        source: source,
        tracks: chunk.tracks.map { .init(speaker: $0.speaker, startedAt: $0.startedAt) })
      let destination = directory(for: recording)
      let partial = destination.appendingPathExtension("partial")
      let manager = FileManager.default
      try manager.createDirectory(
        at: partial, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      for track in chunk.tracks {
        try manager.copyItem(
          at: track.url, to: partial.appendingPathComponent("\(track.speaker.rawValue).m4a"))
      }
      try JSONEncoder().encode(recording).write(
        to: partial.appendingPathComponent("recording.json"),
        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      try manager.moveItem(at: partial, to: destination)
      for track in chunk.tracks {
        do { try manager.removeItem(at: track.url) }
        catch { print("[MeetingRecording] Could not remove archived temporary track: \(error)") }
      }
      return recording
    }
  }

  func recordings(id: UUID? = nil) throws -> [MeetingRecording] {
    try queue.sync {
      let manager = FileManager.default
      guard manager.fileExists(atPath: audioURL.path) else { return [] }
      let meetings = try id.map { [audioDirectory(id: $0)] }
        ?? manager.contentsOfDirectory(
          at: audioURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
      var recordings: [MeetingRecording] = []
      for meeting in meetings {
        guard let meetingId = UUID(uuidString: meeting.lastPathComponent),
          manager.fileExists(atPath: meeting.path)
        else { continue }
        for directory in try manager.contentsOfDirectory(
          at: meeting, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        {
          guard let chunkId = UUID(uuidString: directory.lastPathComponent) else { continue }
          let recording = try JSONDecoder().decode(
            MeetingRecording.self,
            from: Data(contentsOf: directory.appendingPathComponent("recording.json")))
          guard recording.meetingId == meetingId, recording.id == chunkId else {
            throw CocoaError(.fileReadCorruptFile)
          }
          recordings.append(recording)
        }
      }
      return recordings.sorted { $0.startedAt < $1.startedAt }
    }
  }

  func audioSize(id: UUID) throws -> Int64 {
    try recordings(id: id).reduce(Int64(0)) { total, recording in
      try chunk(for: recording).tracks.reduce(total) { bytes, track in
        let attributes = try FileManager.default.attributesOfItem(atPath: track.url.path)
        return bytes + ((attributes[.size] as? NSNumber)?.int64Value ?? 0)
      }
    }
  }

  /// Called at startup, before any capture begins. Never removes finalized audio or meeting data.
  func cleanupPartialRecordings() throws {
    try queue.sync {
      let manager = FileManager.default
      guard manager.fileExists(atPath: audioURL.path) else { return }
      for meeting in try manager.contentsOfDirectory(
        at: audioURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
      {
        guard UUID(uuidString: meeting.lastPathComponent) != nil else { continue }
        for partial in try manager.contentsOfDirectory(
          at: meeting, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        where partial.pathExtension == "partial"
          && UUID(uuidString: partial.deletingPathExtension().lastPathComponent) != nil
        {
          try manager.removeItem(at: partial)
        }
      }
    }
  }
}
