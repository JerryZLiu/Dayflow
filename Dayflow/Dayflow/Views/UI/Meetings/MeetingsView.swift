//
//  MeetingsView.swift
//  Dayflow
//
//  Lists recorded meetings with their notes, AI summary and transcript,
//  following Anarlog's note view: notes and the enhanced summary for one
//  meeting, with its transcript below.
//

import SwiftUI

struct MeetingsView: View {
  @ObservedObject private var insights = MeetingInsights.shared
  @Environment(\.dismiss) private var dismiss
  @State private var selection: UUID?

  init(initialSelection: UUID? = nil) {
    _selection = State(initialValue: initialSelection)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Meetings")
          .font(.custom("Figtree", size: 18))
          .fontWeight(.semibold)
          .foregroundColor(SettingsStyle.text)
        Spacer()
        SettingsSecondaryButton(title: String(localized: "Done"), action: { dismiss() })
          .keyboardShortcut(.cancelAction)
      }
      .padding(16)

      Divider()

      if let error = insights.recordingError {
        Text(error)
          .foregroundColor(SettingsStyle.destructive)
          .padding(12)
      }

      if insights.meetings.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "person.2.wave.2")
            .font(.system(size: 28))
            .foregroundColor(SettingsStyle.meta)
          Text("No meetings yet")
            .font(.custom("Figtree", size: 14))
            .fontWeight(.semibold)
            .foregroundColor(SettingsStyle.text)
          Text("Meetings appear here after Dayflow has recorded a call.")
            .font(.custom("Figtree", size: 12))
            .foregroundColor(SettingsStyle.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HSplitView {
          List(insights.meetings, selection: $selection) { meeting in
            VStack(alignment: .leading, spacing: 2) {
              Text(meeting.displayTitle)
                .font(.custom("Figtree", size: 13))
                .fontWeight(.semibold)
                .lineLimit(1)
              Text(meeting.startDate.formatted(date: .abbreviated, time: .shortened))
                .font(.custom("Figtree", size: 11))
                .foregroundColor(SettingsStyle.secondary)
            }
            .padding(.vertical, 2)
            .tag(meeting.id)
          }
          .frame(minWidth: 200, idealWidth: 230, maxWidth: 300)

          if let id = selection, let meeting = insights.meeting(id: id) {
            MeetingDetailView(meeting: meeting)
              .id(meeting.id)
          } else {
            Text("Select a meeting")
              .font(.custom("Figtree", size: 13))
              .foregroundColor(SettingsStyle.secondary)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
    }
    .frame(minWidth: 820, minHeight: 560)
    .onAppear {
      insights.reload()
      if selection == nil { selection = insights.meetings.first?.id }
    }
  }
}

private struct MeetingDetailView: View {
  let meeting: Meeting
  @ObservedObject private var insights = MeetingInsights.shared
  @State private var title: String
  @State private var notes: String
  @State private var templateId: String
  @State private var confirmsDelete = false
  @State private var recordingId: UUID?
  @State private var audioBytes: Int64 = 0
  @StateObject private var player = MeetingRecordingPlayer()
  @ObservedObject private var capture = MeetingAudioController.shared

  init(meeting: Meeting) {
    self.meeting = meeting
    _title = State(initialValue: meeting.displayTitle)
    _notes = State(initialValue: meeting.record.notes)
    _templateId = State(
      initialValue: meeting.record.templateId ?? MeetingAudioPreferences.defaultTemplateId ?? "")
  }

  private var isSummarizing: Bool { insights.summarizing.contains(meeting.id) }
  private var isRetranscribing: Bool { insights.retranscribing.contains(meeting.id) }
  private var isBusy: Bool {
    isSummarizing || isRetranscribing || capture.hasPendingAudio(id: meeting.id)
  }
  private var retainedRecordings: [MeetingRecording] {
    insights.recordings.filter { $0.meetingId == meeting.id }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        header
        recordingSection
        notesSection
        summarySection
        transcriptSection
      }
      .padding(20)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .confirmationDialog(
      "Delete this meeting?", isPresented: $confirmsDelete, titleVisibility: .visible
    ) {
      Button("Delete", role: .destructive) {
        player.stop()
        insights.delete(id: meeting.id)
      }
    } message: {
      Text("Its recordings, transcript, notes and summary are removed from this Mac.")
    }
    .onDisappear { player.stop() }
    .task(id: retainedRecordings.map(\.id)) {
      if recordingId == nil { recordingId = retainedRecordings.first?.id }
      do {
        audioBytes = try insights.audioSize(id: meeting.id)
        audioReadError = nil
      }
      catch { audioReadError = error.localizedDescription }
    }
  }

  @State private var audioReadError: String?

  @ViewBuilder private var recordingSection: some View {
    if !retainedRecordings.isEmpty {
      section("Recording") {
        HStack(spacing: 8) {
          Picker("Recording chunk", selection: $recordingId) {
            ForEach(retainedRecordings) { recording in
              Text(recording.startedAt.formatted(date: .omitted, time: .shortened))
                .tag(Optional(recording.id))
            }
          }
          .frame(width: 140)
          .onChange(of: recordingId) { player.stop() }
          SettingsSecondaryButton(
            title: player.isPlaying ? String(localized: "Stop") : String(localized: "Play"),
            systemImage: player.isPlaying ? "stop.fill" : "play.fill",
            action: {
              if player.isPlaying { player.stop() }
              else if let recording = retainedRecordings.first(where: { $0.id == recordingId }) {
                player.play(insights.recordingChunk(recording))
              }
            })
          SettingsSecondaryButton(
            title: String(localized: "Show in Finder"),
            action: { insights.showAudioInFinder(id: meeting.id) })
          Text(ByteCountFormatter.string(fromByteCount: audioBytes, countStyle: .file))
            .foregroundColor(SettingsStyle.secondary)
        }
        Text("Play both microphone and system tracks for the selected chunk.")
          .font(.custom("Figtree", size: 11))
          .foregroundColor(SettingsStyle.meta)
        SettingsSecondaryButton(
          title: isRetranscribing
            ? String(localized: "Retranscribing…") : String(localized: "Retranscribe"),
          isDisabled: isBusy || !MeetingAudioPreferences.isEnabled,
          action: { Task { await insights.retranscribe(id: meeting.id) } })
        Text("Retranscription uses the current engine and replaces the transcript. The API engine uploads the kept audio again.")
          .font(.custom("Figtree", size: 11))
          .foregroundColor(SettingsStyle.meta)
        if let error = player.errorMessage ?? audioReadError {
          Text(error).foregroundColor(SettingsStyle.destructive)
        }
      }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 6) {
      TextField("Title", text: $title)
        .textFieldStyle(.plain)
        .font(.custom("Figtree", size: 20))
        .fontWeight(.semibold)
        .onSubmit { insights.updateTitle(title, for: meeting.id) }
      HStack(spacing: 8) {
        Text(timeRange)
        if let source = meeting.source { Text("· " + source) }
        if !meeting.record.linkedCardIds.isEmpty {
          Text("· Added to \(meeting.record.linkedCardIds.count) timeline card(s)")
        }
        Spacer()
        SettingsSecondaryButton(
          title: String(localized: "Export"), systemImage: "square.and.arrow.up",
          action: { insights.exportMarkdown(id: meeting.id) })
        SettingsSecondaryButton(
          title: String(localized: "Delete"), systemImage: "trash",
          isDisabled: isBusy,
          action: { confirmsDelete = true })
      }
      .font(.custom("Figtree", size: 12))
      .foregroundColor(SettingsStyle.secondary)
    }
  }

  private var timeRange: String {
    let start = meeting.startDate.formatted(date: .abbreviated, time: .shortened)
    let end = meeting.endDate.formatted(date: .omitted, time: .shortened)
    return "\(start) – \(end)"
  }

  private var notesSection: some View {
    section("Notes") {
      TextEditor(text: $notes)
        .font(.custom("Figtree", size: 13))
        .scrollContentBackground(.hidden)
        .padding(6)
        .frame(minHeight: 90)
        .background(RoundedRectangle(cornerRadius: 7).fill(SettingsStyle.editorFill))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(SettingsStyle.editorBorder))
        .onChange(of: notes) { _, newValue in insights.updateNotes(newValue, for: meeting.id) }
      Text("Your notes are merged into the summary.")
        .font(.custom("Figtree", size: 11))
        .foregroundColor(SettingsStyle.meta)
    }
  }

  private var summarySection: some View {
    section("Summary") {
      HStack(spacing: 8) {
        Picker("Template", selection: $templateId) {
          Text("Automatic").tag("")
          ForEach(MeetingTemplates.all) { Text(verbatim: $0.title).tag($0.id) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 220)
        .onChange(of: templateId) { _, newValue in
          insights.updateTemplate(newValue.isEmpty ? nil : newValue, for: meeting.id)
        }
        SettingsSecondaryButton(
          title: summarizeTitle,
          systemImage: "sparkles",
          isDisabled: isBusy || meeting.lines.isEmpty,
          action: { Task { await insights.summarize(id: meeting.id) } })
        if isSummarizing { ProgressView().controlSize(.small) }
      }
      Text("Sends the transcript and your notes to the AI provider set up for Dayflow.")
        .font(.custom("Figtree", size: 11))
        .foregroundColor(SettingsStyle.meta)
      if let error = insights.errors[meeting.id] {
        Text(error)
          .font(.custom("Figtree", size: 12))
          .foregroundColor(SettingsStyle.destructive)
      }
      if let summary = meeting.record.summary {
        Text(
          (try? AttributedString(
            markdown: summary,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(summary)
        )
        .font(.custom("Figtree", size: 13))
        .foregroundColor(SettingsStyle.text)
        .textSelection(.enabled)
      }
    }
  }

  private var summarizeTitle: String {
    if isSummarizing { return String(localized: "Summarizing…") }
    return meeting.record.summary == nil
      ? String(localized: "Summarize") : String(localized: "Summarize again")
  }

  private var transcriptSection: some View {
    section("Transcript") {
      if meeting.lines.isEmpty {
        Text("No speech was transcribed.")
          .font(.custom("Figtree", size: 12))
          .foregroundColor(SettingsStyle.secondary)
      }
      ForEach(Array(meeting.lines.enumerated()), id: \.offset) { _, line in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Text(Date(timeIntervalSince1970: line.start).formatted(date: .omitted, time: .shortened))
            .font(.custom("Figtree", size: 11))
            .foregroundColor(SettingsStyle.meta)
            .frame(width: 56, alignment: .leading)
          Text(line.speaker.promptLabel)
            .font(.custom("Figtree", size: 12))
            .fontWeight(.semibold)
            .foregroundColor(SettingsStyle.text)
            .frame(width: 52, alignment: .leading)
          Text(line.text)
            .font(.custom("Figtree", size: 13))
            .foregroundColor(SettingsStyle.text)
            .textSelection(.enabled)
        }
      }
    }
  }

  private func section<Content: View>(
    _ title: LocalizedStringKey, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.custom("Figtree", size: 12))
        .fontWeight(.semibold)
        .foregroundColor(SettingsStyle.secondary)
        .textCase(.uppercase)
      content()
    }
  }
}
