import AppKit
import SwiftUI

/// The "Support" tab: email, Discord, and calendar links, plus a debug log copy button.
struct BugReportView: View {
  @Environment(\.dayflowTheme) private var theme
  @Environment(\.stylePreviewAfter) private var stylePreviewAfter

  /// "After" softens the button borders; "Before" keeps the shipped look.
  private var buttonBorderColor: Color {
    stylePreviewAfter
      ? (theme.isDark ? Color(hex: "777777") : Color(hex: "D0D0D0"))
      : theme.textPrimary
  }

  private let emailAddress = "jerry@dayflow.so"
  private let discordInviteURL = URL(string: "https://discord.gg/9YPAtctE6k")
  private let callBookingURL = URL(string: "https://cal.com/jerry-liu/15min")

  @State private var didCopyEmail = false
  @State private var copyResetTask: DispatchWorkItem? = nil
  @State private var didCopyDebugLogs = false
  @State private var isCopyingDebugLogs = false
  @State private var debugCopyResetTask: DispatchWorkItem? = nil

  var body: some View {
    VStack(spacing: 24) {
      VStack(spacing: 10) {
        Text("Thanks for using Dayflow")
          .font(.custom("InstrumentSerif-Regular", size: 40))
          .foregroundColor(theme.textPrimary)

        Text(
          "Bugs, feedback, questions, anything. Reach out below, and paste in the debug logs if you can; they help us actually fix things."
        )
        .font(.custom("Figtree", size: 16))
        .foregroundColor(theme.textSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 520)
      }

      contactLinks
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.top, 48)
    .padding(.bottom, 28)
    .padding(.horizontal, 48)
  }

  // MARK: Links

  private var contactLinks: some View {
    HStack(spacing: 12) {
      linkButton(
        title: String(localized: "Email"), systemImage: "envelope.fill", action: composeEmail)

      DayflowSurfaceButton(
        action: openDiscord,
        content: {
          HStack(spacing: 9) {
            Image("DiscordGlyph")
              .resizable()
              .renderingMode(.original)
              .aspectRatio(contentMode: .fit)
              .frame(width: 18, height: 14)
            Text("Join Discord")
              .font(.custom("Figtree", size: 14).weight(.semibold))
          }
        },
        background: theme.secondaryButtonFill,
        foreground: theme.textPrimary,
        borderColor: buttonBorderColor,
        cornerRadius: 14,
        horizontalPadding: 18,
        verticalPadding: 11,
        showShadow: true
      )

      linkButton(
        title: String(localized: "Book a call"), systemImage: "calendar.badge.clock",
        action: bookCall)

      Spacer(minLength: 0)

      textButton(
        didCopyEmail ? String(localized: "Copied!") : String(localized: "Copy email"),
        action: copyEmail)
      textButton(
        didCopyDebugLogs
          ? String(localized: "Copied!")
          : (isCopyingDebugLogs
            ? String(localized: "Preparing…") : String(localized: "Copy debug logs")),
        action: copyDebugLogs
      )
    }
    .frame(maxWidth: 680)
  }

  private func linkButton(title: String, systemImage: String, action: @escaping () -> Void)
    -> some View
  {
    DayflowSurfaceButton(
      action: action,
      content: {
        HStack(spacing: 9) {
          Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
          Text(title)
            .font(.custom("Figtree", size: 14).weight(.semibold))
        }
      },
      background: theme.secondaryButtonFill,
      foreground: theme.textPrimary,
      borderColor: buttonBorderColor,
      cornerRadius: 14,
      horizontalPadding: 18,
      verticalPadding: 11,
      showShadow: true
    )
  }

  private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.custom("Figtree", size: 13).weight(.medium))
        .foregroundColor(theme.textMuted)
        .underline()
    }
    .buttonStyle(.plain)
    .pointingHandCursor()
  }

  // MARK: Actions

  private func composeEmail() {
    var components = URLComponents()
    components.scheme = "mailto"
    components.path = emailAddress
    components.queryItems = [
      URLQueryItem(name: "subject", value: "Dayflow feedback")
    ]

    guard let url = components.url else { return }
    NSWorkspace.shared.open(url)
  }

  private func copyEmail() {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(emailAddress, forType: .string)
    withAnimation(.easeOut(duration: 0.2)) {
      didCopyEmail = true
    }

    copyResetTask?.cancel()
    let work = DispatchWorkItem {
      withAnimation(.easeInOut(duration: 0.25)) {
        didCopyEmail = false
      }
      self.copyResetTask = nil
    }
    copyResetTask = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
  }

  private func openDiscord() {
    guard let url = discordInviteURL else { return }
    NSWorkspace.shared.open(url)
  }

  private func bookCall() {
    guard let url = callBookingURL else { return }
    NSWorkspace.shared.open(url)
  }

  private func copyDebugLogs() {
    guard !isCopyingDebugLogs else { return }

    isCopyingDebugLogs = true

    Task.detached(priority: .userInitiated) {
      let snapshot = DebugLogSnapshot.makeCurrent()

      await MainActor.run {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snapshot.text, forType: .string)

        withAnimation(.easeOut(duration: 0.2)) {
          didCopyDebugLogs = true
        }

        debugCopyResetTask?.cancel()
        let work = DispatchWorkItem {
          withAnimation(.easeInOut(duration: 0.25)) {
            didCopyDebugLogs = false
          }
          self.debugCopyResetTask = nil
        }
        debugCopyResetTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)

        isCopyingDebugLogs = false
      }
    }
  }
}

#Preview {
  BugReportView()
}
