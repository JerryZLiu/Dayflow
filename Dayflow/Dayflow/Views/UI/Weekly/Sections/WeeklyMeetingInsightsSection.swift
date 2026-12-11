import SwiftUI

/// The week's meetings with what their existing summaries decided and left
/// to do. Reads the meetings already on this Mac; it never asks the AI
/// provider for anything. Each meeting opens in the Meetings sheet.
struct WeeklyMeetingInsightsSection: View {
  static let maxItemsPerList = 5

  let weekRange: WeeklyDateRange

  @ObservedObject private var insights = MeetingInsights.shared
  @State private var hasLoaded = false
  @State private var openMeeting: OpenMeeting?

  private struct OpenMeeting: Identifiable {
    let id: UUID
  }

  private var weekMeetings: [WeeklyMeetingInsight] {
    WeeklyMeetingInsightsBuilder.build(
      meetings: insights.meetings, weekRange: weekRange, summarizing: insights.summarizing)
  }

  var body: some View {
    let meetings = weekMeetings
    Group {
      // Stay out of the way for people who never recorded a meeting.
      if !hasLoaded || !meetings.isEmpty || MeetingAudioPreferences.isEnabled {
        card(meetings)
      }
    }
    .task(id: weekRange.weekStart) {
      await insights.refresh()
      hasLoaded = true
    }
    .sheet(item: $openMeeting) { MeetingsView(initialSelection: $0.id) }
  }

  private func card(_ meetings: [WeeklyMeetingInsight]) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Meetings")
        .font(.custom("InstrumentSerif-Regular", size: 24))
        .foregroundStyle(WeeklyPalette.title)

      if !hasLoaded {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          bodyText(String(localized: "Loading meetings…"))
        }
      } else if meetings.isEmpty {
        bodyText(String(localized: "No meetings were recorded this week."))
      } else {
        VStack(alignment: .leading, spacing: 20) {
          ForEach(Array(meetings.enumerated()), id: \.element.id) { index, meeting in
            if index > 0 {
              Rectangle().fill(WeeklyPalette.divider).frame(height: 1)
            }
            meetingRow(meeting)
          }
        }
      }
    }
    .padding(.horizontal, 36)
    .padding(.vertical, 28)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(WeeklyPalette.cardFillStrong)
    .overlay(
      RoundedRectangle(cornerRadius: 4, style: .continuous)
        .stroke(WeeklyPalette.cardBorder, lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
  }

  private func meetingRow(_ meeting: WeeklyMeetingInsight) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(meeting.title)
          .font(.custom("Figtree-Bold", size: 14))
          .foregroundStyle(WeeklyPalette.text)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 8)
        Button(String(localized: "Open meeting")) { openMeeting = OpenMeeting(id: meeting.id) }
          .buttonStyle(.plain)
          .font(.custom("Figtree-Medium", size: 12))
          .foregroundStyle(WeeklyPalette.accent)
          .pointingHandCursorOnHover(enabled: true)
      }
      Text(metaText(meeting))
        .font(.custom("Figtree-Regular", size: 11))
        .foregroundStyle(WeeklyPalette.secondaryText)

      switch meeting.status {
      case .summarized:
        if let overview = meeting.overview {
          markdownText(overview, size: 13)
        }
        itemList(String(localized: "Decisions"), meeting.decisions)
        itemList(String(localized: "Action items"), meeting.actionItems)
      case .summarizing:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          bodyText(String(localized: "Summarizing…"))
        }
      case .unsummarized:
        bodyText(String(localized: "Not summarized yet. Open the meeting to summarize it."))
      case .noSpeech:
        bodyText(String(localized: "No speech was transcribed."))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func itemList(_ title: String, _ items: [String]) -> some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.custom("Figtree-Medium", size: 11))
          .foregroundStyle(WeeklyPalette.secondaryText)
        ForEach(Array(items.prefix(Self.maxItemsPerList).enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "•")
              .font(.custom("Figtree-Regular", size: 12))
              .foregroundStyle(WeeklyPalette.secondaryText)
            markdownText(item, size: 12)
          }
        }
        if items.count > Self.maxItemsPerList {
          Text("\(items.count - Self.maxItemsPerList) more in the meeting")
            .font(.custom("Figtree-Regular", size: 11))
            .foregroundStyle(WeeklyPalette.mutedText)
        }
      }
      .padding(.top, 4)
    }
  }

  private func metaText(_ meeting: WeeklyMeetingInsight) -> String {
    let start = meeting.startDate.formatted(
      .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    let end = meeting.endDate.formatted(date: .omitted, time: .shortened)
    var text = "\(start) – \(end)"
    if let source = meeting.source { text += " · " + source }
    return text
  }

  private func markdownText(_ text: String, size: CGFloat) -> some View {
    Text(
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(text)
    )
    .font(.custom("Figtree-Regular", size: size))
    .foregroundStyle(WeeklyPalette.text)
    .lineSpacing(2)
    .fixedSize(horizontal: false, vertical: true)
    .textSelection(.enabled)
  }

  private func bodyText(_ text: String) -> some View {
    Text(text)
      .font(.custom("Figtree-Regular", size: 13))
      .foregroundStyle(WeeklyPalette.secondaryText)
      .lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
  }
}
