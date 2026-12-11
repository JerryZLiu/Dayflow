import SwiftUI

/// Opt-in weekly card that points out repeated workflows worth automating. Repetition is
/// detected on-device; the configured AI provider is only asked when the user requests
/// suggestions, and only with the matching card excerpts. Suggestions are read-only.
struct WeeklyWorkflowInsightsSection: View {
  static let enabledKey = "weeklyWorkflowInsightsEnabled"

  let candidates: [WorkflowCandidate]

  @AppStorage(Self.enabledKey) private var isEnabled = false
  @Environment(\.dayflowTheme) private var theme
  @State private var phase: Phase = .idle

  private enum Phase {
    case idle
    case loading
    case loaded([WorkflowSuggestion])
    case failed(String)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .firstTextBaseline) {
        Text("Workflow insights")
          .font(.custom("InstrumentSerif-Regular", size: 24))
          .foregroundStyle(WeeklyPalette.title)
        Spacer()
        if isEnabled {
          Button(String(localized: "Turn off")) {
            isEnabled = false
            phase = .idle
          }
          .buttonStyle(.plain)
          .font(.custom("Figtree-Regular", size: 12))
          .foregroundStyle(WeeklyPalette.secondaryText)
          .pointingHandCursorOnHover(enabled: true)
        }
      }

      if isEnabled {
        enabledContent
      } else {
        disabledContent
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

  private var disabledContent: some View {
    VStack(alignment: .leading, spacing: 14) {
      bodyText(
        String(
          localized:
            "Spot tasks you repeat across days and get up to three ideas for automating them, each linked to the activities it's based on. Dayflow never acts on them."
        ))
      primaryButton(String(localized: "Turn on")) { isEnabled = true }
    }
  }

  @ViewBuilder
  private var enabledContent: some View {
    if candidates.isEmpty {
      bodyText(
        String(
          localized:
            "No repeated workflows yet. Patterns show up once something happens at least three times on two or more days."
        ))
    } else {
      switch phase {
      case .idle:
        VStack(alignment: .leading, spacing: 14) {
          bodyText(
            String(
              localized:
                "Found \(candidates.count) repeated patterns this week. Suggesting automations sends their activity titles and summaries to your selected AI provider."
            ))
          primaryButton(String(localized: "Suggest automations"), action: generate)
        }
      case .loading:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          bodyText(String(localized: "Looking for automation ideas…"))
        }
      case .failed(let message):
        VStack(alignment: .leading, spacing: 14) {
          bodyText(message)
          primaryButton(String(localized: "Try again"), action: generate)
        }
      case .loaded(let suggestions) where suggestions.isEmpty:
        bodyText(
          String(
            localized:
              "Nothing here looks worth automating yet. The repeated patterns didn't point to a clear, safe automation."
          ))
      case .loaded(let suggestions):
        VStack(alignment: .leading, spacing: 20) {
          ForEach(suggestions) { suggestion in
            suggestionRow(suggestion)
          }
        }
      }
    }
  }

  private func suggestionRow(_ suggestion: WorkflowSuggestion) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(suggestion.title)
        .font(.custom("Figtree-Bold", size: 14))
        .foregroundStyle(WeeklyPalette.text)
      Text(suggestion.automationIdea)
        .font(.custom("Figtree-Regular", size: 13))
        .foregroundStyle(WeeklyPalette.text)
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 3) {
        Text("Based on")
          .font(.custom("Figtree-Medium", size: 11))
          .foregroundStyle(WeeklyPalette.secondaryText)
        ForEach(suggestion.evidence) { item in
          Text("\(item.day) · \(item.startTimestamp) · \(item.title)")
            .font(.custom("Figtree-Regular", size: 11))
            .foregroundStyle(WeeklyPalette.secondaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            .textSelection(.enabled)
        }
      }
      .padding(.top, 4)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func bodyText(_ text: String) -> some View {
    Text(text)
      .font(.custom("Figtree-Regular", size: 13))
      .foregroundStyle(WeeklyPalette.secondaryText)
      .lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.custom("Figtree-Medium", size: 13))
        .foregroundStyle(theme.primaryButtonText)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(theme.primaryButtonFill)
        )
    }
    .buttonStyle(.plain)
    .pointingHandCursorOnHover(enabled: true)
  }

  private func generate() {
    let candidates = candidates
    phase = .loading
    Task { @MainActor in
      do {
        phase = .loaded(try await WorkflowInsightsGenerator.generate(candidates: candidates))
      } catch {
        phase = .failed(
          (error as? LocalizedError)?.errorDescription
            ?? String(localized: "Couldn't reach your AI provider. Check it in Settings and try again."))
      }
    }
  }
}
