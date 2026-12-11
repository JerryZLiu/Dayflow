//
//  MeetingInsights.swift
//  Dayflow
//
//  Lists meetings, keeps their notes and titles, and writes AI summaries
//  with whatever provider the user configured for Dayflow (LLMService), the
//  way Anarlog "enhances" a note: the transcript and the user's notes go in,
//  a structured Markdown summary comes out, then a short title.
//

import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class MeetingInsights: ObservableObject {
  static let shared = MeetingInsights()

  @Published private(set) var meetings: [Meeting] = []
  @Published private(set) var summarizing: Set<UUID> = []
  @Published private(set) var errors: [UUID: String] = [:]
  @Published private(set) var recordings: [MeetingRecording] = []
  @Published private(set) var retranscribing: Set<UUID> = []
  @Published private(set) var recordingError: String?

  private let store: MeetingTranscriptStore
  private let generateText: (String) async throws -> String
  private let updateCardLinks: (Meeting, String?) throws -> [Int64]

  init(
    store: MeetingTranscriptStore = .shared,
    generateText: @escaping (String) async throws -> String = {
      try await LLMService.shared.generateText(prompt: $0)
    },
    updateCardLinks: @escaping (Meeting, String?) throws -> [Int64] = {
      try StorageManager.shared.updateMeetingCardLinks($0, block: $1)
    }
  ) {
    self.store = store
    self.generateText = generateText
    self.updateCardLinks = updateCardLinks
  }

  func reload() {
    let transcripts = store.transcripts(from: 0, to: Int.max)
    do {
      recordings = try store.recordings()
      recordingError = nil
    } catch {
      recordingError = error.localizedDescription
    }
    meetings = MeetingAssembly.meetings(
      from: transcripts, records: store.records(), recordings: recordings)
  }

  /// `reload()` with the disk reads off the main thread.
  func refresh() async {
    let store = store
    meetings = await Task.detached(priority: .userInitiated) {
      MeetingAssembly.meetings(
        from: store.transcripts(from: 0, to: Int.max), records: store.records())
    }.value
  }

  func meeting(id: UUID) -> Meeting? { meetings.first { $0.id == id } }

  /// Called by the capture controller once a meeting's last chunk is saved.
  func meetingDidEnd(id: UUID) {
    reload()
    guard MeetingAudioPreferences.autoSummarize, meeting(id: id) != nil else { return }
    Task { await summarize(id: id) }
  }

  // MARK: Editing

  func updateTitle(_ title: String, for id: UUID) {
    update(id) {
      $0.title = title
      $0.titleEditedByUser = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  func updateNotes(_ notes: String, for id: UUID) {
    update(id) { $0.notes = notes }
  }

  func updateTemplate(_ templateId: String?, for id: UUID) {
    update(id) { $0.templateId = templateId }
  }

  func delete(id: UUID) {
    guard !retranscribing.contains(id), !summarizing.contains(id) else { return }
    guard !MeetingAudioController.shared.hasPendingAudio(id: id) else { return }
    guard let meeting = meeting(id: id) else { return }
    guard unlink(meeting) else { return }
    let transcriptIds = store.transcripts(from: meeting.startTs, to: meeting.endTs + 1)
      .filter { ($0.sessionId ?? $0.id) == id }
      .map(\.id)
    do {
      try store.deleteMeeting(id: id, transcriptIds: transcriptIds)
      errors[id] = nil
      reload()
    } catch {
      errors[id] = error.localizedDescription
    }
  }

  func recordingChunk(_ recording: MeetingRecording) -> MeetingAudioChunk {
    store.chunk(for: recording)
  }

  func audioSize(id: UUID) throws -> Int64 { try store.audioSize(id: id) }

  func showAudioInFinder(id: UUID) {
    NSWorkspace.shared.activateFileViewerSelecting([store.audioDirectory(id: id)])
  }

  func retranscribe(id: UUID) async {
    guard MeetingAudioPreferences.isEnabled,
      !retranscribing.contains(id), !summarizing.contains(id),
      !MeetingAudioController.shared.hasPendingAudio(id: id)
    else { return }
    retranscribing.insert(id)
    errors[id] = nil
    defer { retranscribing.remove(id) }
    do {
      let retained = try store.recordings(id: id)
      let transcriber = MeetingTranscriber(store: store)
      for recording in retained { try await transcriber.retranscribe(recording) }
      reload()
    } catch {
      reload()
      errors[id] = error.localizedDescription
    }
  }

  private func update(_ id: UUID, _ change: (inout MeetingRecord) -> Void) {
    guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
    var record = meetings[index].record
    change(&record)
    record.endTs = max(record.endTs, meetings[index].endTs)
    meetings[index].record = record
    store.save(record)
  }

  // MARK: Summary

  func summarize(id: UUID) async {
    guard let meeting = meeting(id: id), !summarizing.contains(id),
      !retranscribing.contains(id)
    else { return }
    guard !meeting.lines.isEmpty || !meeting.record.notes.isEmpty else { return }
    summarizing.insert(id)
    errors[id] = nil
    defer { summarizing.remove(id) }

    let language = MeetingSummaryPrompt.language()
    let templateId = meeting.record.templateId ?? MeetingAudioPreferences.defaultTemplateId
    let prompt = MeetingSummaryPrompt.render(
      .init(
        title: meeting.record.titleEditedByUser ? meeting.record.title : nil,
        startedAt: meeting.startDate, endedAt: meeting.endDate,
        notes: meeting.record.notes, lines: meeting.lines,
        template: MeetingTemplates.template(id: templateId),
        language: language, currentDate: Date()))
    do {
      let summary = MeetingSummaryPrompt.cleanSummary(try await generateText(prompt))
      guard !summary.isEmpty else { throw MeetingInsightsError.emptySummary }
      var title: String?
      if !meeting.record.titleEditedByUser {
        title = try? MeetingSummaryPrompt.parseTitle(
          await generateText(
            MeetingSummaryPrompt.titlePrompt(
              summary: summary, language: language, currentDate: Date())))
      }
      update(id) {
        $0.summary = summary
        $0.templateId = templateId
        $0.summarizedAt = Date()
        if let title { $0.title = title }
      }
      if let updated = self.meeting(id: id) { link(updated) }
      AnalyticsService.shared.capture(
        "meeting_summary_generated", ["template": templateId ?? "auto", "trigger": "app"])
    } catch {
      errors[id] = error.localizedDescription
    }
  }

  // MARK: Timeline cards

  /// Puts the summary into every overlapping card's detailed summary,
  /// replacing the meeting's earlier text there.
  func link(_ meeting: Meeting) {
    guard let summary = meeting.record.summary, !summary.isEmpty else { return }
    let block = MeetingCardLink.block(title: meeting.displayTitle, summary: summary)
    do {
      let linked = try updateCardLinks(meeting, block)
      update(meeting.id) {
        $0.linkedCardIds = linked
        $0.linkedText = linked.isEmpty ? nil : block
      }
      errors[meeting.id] = nil
      NotificationCenter.default.post(name: .timelineCardUpdatedExternally, object: nil)
    } catch {
      errors[meeting.id] = error.localizedDescription
    }
  }

  private func unlink(_ meeting: Meeting) -> Bool {
    guard meeting.record.linkedText != nil else { return true }
    do {
      _ = try updateCardLinks(meeting, nil)
      errors[meeting.id] = nil
      NotificationCenter.default.post(name: .timelineCardUpdatedExternally, object: nil)
      return true
    } catch {
      errors[meeting.id] = error.localizedDescription
      return false
    }
  }

  // MARK: Export

  func exportMarkdown(id: UUID) {
    guard let meeting = meeting(id: id) else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
    panel.nameFieldStringValue = MeetingMarkdownExport.fileName(for: meeting)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try MeetingMarkdownExport.markdown(for: meeting).write(
        to: url, atomically: true, encoding: .utf8)
    } catch {
      errors[id] = error.localizedDescription
    }
  }
}

enum MeetingInsightsError: LocalizedError {
  case emptySummary
  case cardLinkConflict(Int64)

  var errorDescription: String? {
    switch self {
    case .emptySummary:
      return String(localized: "The AI provider returned an empty summary. Try again.")
    case .cardLinkConflict(let id):
      return String(localized: "Timeline card \(id) changed while updating meeting links. Try again.")
    }
  }
}
