//
//  SpringSplashView.swift
//  Dayflow
//
//  A one-time splash that introduces Spring (Dayflow for Slack). It goes to people who
//  have the Slack app installed and use Claude or ChatGPT as a Dayflow provider, since
//  Spring needs both. AppRootView decides when it's safe to show; this file holds who
//  qualifies, whether they've seen it, and the card itself.
//

import AppKit
import SwiftUI

enum SpringSplash {
  /// Where "Get early access" goes.
  static let downloadURL = URL(string: "https://dayflow.so/spring")!

  private static let slackBundleID = "com.tinyspeck.slackmacgap"
  private static let seenKey = "springSplashSeen"

  /// Set when the person clicks either button, so a splash hidden behind the launch
  /// video or closed by quitting the app still shows next time.
  static var hasBeenSeen: Bool {
    UserDefaults.standard.bool(forKey: seenKey)
  }

  static func markSeen() {
    UserDefaults.standard.set(true, forKey: seenKey)
  }

  /// Covers both the Mac App Store and the direct-download Slack. Doesn't launch Slack.
  static var isSlackInstalled: Bool {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: slackBundleID) != nil
  }

  /// Claude or ChatGPT, whichever Dayflow uses as its main or backup provider.
  /// nil when Dayflow uses neither.
  static var chatProvider: LLMProviderID? {
    guard let routing = try? LLMProviderRoutingStore.load() else { return nil }
    return [routing.primary, routing.secondary]
      .compactMap { $0 }
      .first { $0 == .claude || $0 == .chatGPT }
  }

  /// PostHog flag that decides how many people see the splash: set its rollout
  /// percentage in PostHog. Nobody sees it while the flag is missing, off, hasn't
  /// loaded yet, or analytics is turned off.
  static let rolloutFlagKey = "spring-splash"

  static var isInRollout: Bool {
    (AnalyticsService.shared.featureFlagValue(rolloutFlagKey) as? Bool) == true
  }

  /// Everything but the flag: hasn't seen it, has Slack, and uses Claude or ChatGPT.
  static var couldSee: Bool {
    !hasBeenSeen && chatProvider != nil && isSlackInstalled
  }

  /// The flag is checked last so PostHog only records people who could see the splash.
  static var isEligible: Bool {
    couldSee && isInRollout
  }

  private static let rolloutRefreshInterval: TimeInterval = 30 * 60
  @MainActor private static var lastRolloutRefresh: Date?

  /// PostHog only fetches flags at launch, and Dayflow often runs for days, so a rollout
  /// change would otherwise wait for a relaunch. Call this when Dayflow comes to the
  /// front: it fetches fresh flags at most every 30 minutes, only for people who could
  /// see the splash. The splash is rechecked when `AnalyticsService.featureFlagsDidLoad`
  /// fires.
  @MainActor static func refreshRolloutIfStale() {
    guard couldSee else { return }
    if let lastRolloutRefresh,
      Date().timeIntervalSince(lastRolloutRefresh) < rolloutRefreshInterval
    {
      return
    }
    lastRolloutRefresh = Date()
    AnalyticsService.shared.reloadFeatureFlags()
  }
}

/// One showing of the splash, with the provider the account line names.
struct SpringSplashPresentation: Equatable {
  let provider: LLMProviderID?
}

/// The centered Spring card over a light tint, so Dayflow stays visible behind it.
struct SpringSplashOverlay: View {
  @Environment(\.dayflowTheme) private var theme
  let provider: LLMProviderID?
  let onGet: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    ZStack {
      theme.sheetOverlay
        .ignoresSafeArea()

      SpringSplashCard(provider: provider, onGet: onGet, onDismiss: onDismiss)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Clicks on the backdrop don't reach the app underneath.
    .contentShape(Rectangle())
    .onTapGesture {}
  }
}

private struct SpringSplashCard: View {
  @Environment(\.dayflowTheme) private var theme
  let provider: LLMProviderID?
  let onGet: () -> Void
  let onDismiss: () -> Void
  @State private var isVisible = false

  private static let width: CGFloat = 400
  private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

  /// "It runs on your Claude account, the same one Dayflow uses."
  private var accountLine: String {
    switch provider {
    case .claude:
      return String(localized: "It runs on your Claude account, the same one Dayflow uses.")
    case .chatGPT:
      return String(localized: "It runs on your ChatGPT account, the same one Dayflow uses.")
    default:
      return String(localized: "It runs on the Claude or ChatGPT account you already use.")
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      header

      VStack(spacing: 24) {
        VStack(alignment: .leading, spacing: 10) {
          Text(
            "Spring gives you AI teammates in Slack that help with anything you'd ask a colleague. With autodrafts, when someone's waiting on you, a reply in your voice is already in the message box."
          )
          .font(.custom("Figtree", size: 15))
          .foregroundStyle(theme.textPrimary)
          .fixedSize(horizontal: false, vertical: true)

          Text(accountLine)
            .font(.custom("Figtree", size: 13))
            .foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        buttons
      }
      .padding(24)
    }
    .frame(width: Self.width)
    .background(Self.shape.fill(.ultraThinMaterial))
    .background(
      Self.shape.fill(theme.isDark ? Color(hex: "272F43") : Color(hex: "FFFBF9").opacity(0.95))
    )
    .clipShape(Self.shape)
    .overlay(
      Self.shape.strokeBorder(
        theme.isDark ? Color(hex: "5B5B5B") : Color(hex: "E3DAD1"), lineWidth: 1)
    )
    .shadow(
      color: theme.isDark ? Color.black.opacity(0.45) : Color(hex: "D9CCC0").opacity(0.7),
      radius: 24, x: 0, y: 10
    )
    .scaleEffect(isVisible ? 1 : 0.96)
    .opacity(isVisible ? 1 : 0)
    .onAppear {
      withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
        isVisible = true
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Introducing Spring")
  }

  /// A pale yellow-to-green band with a soft glow, and the Spring name on it.
  /// The band stays light in dark mode, so its text color is fixed.
  private var header: some View {
    ZStack {
      LinearGradient(
        colors: [Color(hex: "FFF1B3"), Color(hex: "C8EBD3")],
        startPoint: .topLeading, endPoint: .bottomTrailing
      )

      RadialGradient(
        colors: [Color.white.opacity(0.75), Color.white.opacity(0)],
        center: UnitPoint(x: 0.3, y: 0.2), startRadius: 0, endRadius: 220
      )

      VStack(spacing: 2) {
        Text("New from Dayflow")
          .font(.custom("Figtree", size: 12).weight(.medium))
          .foregroundStyle(Color(hex: "5A6B52"))
        // Verbatim so translations never turn the product name into the season.
        Text(verbatim: "Spring")
          .font(.custom("InstrumentSerif-Regular", size: 64))
          .foregroundStyle(Color(hex: "2F3A2A"))
      }
    }
    .frame(height: 150)
  }

  private var buttons: some View {
    VStack(spacing: 10) {
      Button(action: onGet) {
        Text("Get early access")
          .font(.custom("Figtree", size: 14).weight(.medium))
          .foregroundStyle(theme.primaryButtonText)
          .frame(maxWidth: .infinity)
          .frame(height: 40)
          .background(Capsule().fill(theme.primaryButtonFill))
          .overlay(InnerGlow(shape: Capsule(), color: theme.primaryButtonInnerGlow, radius: 3))
          .overlay(
            Capsule().strokeBorder(theme.primaryButtonBorder, lineWidth: theme.isDark ? 0.5 : 0.75)
          )
      }
      .buttonStyle(.plain)
      .pointingHandCursor()

      Button(action: onDismiss) {
        Text("Not now")
          .font(.custom("Figtree", size: 14).weight(theme.isDark ? .medium : .regular))
          .foregroundStyle(theme.secondaryButtonText)
          .frame(maxWidth: .infinity)
          .frame(height: 40)
          .background(RoundedRectangle(cornerRadius: 20).fill(theme.secondaryButtonFill))
          .overlay(
            RoundedRectangle(cornerRadius: 20)
              .strokeBorder(theme.secondaryButtonBorder, lineWidth: theme.isDark ? 1 : 0.75)
          )
      }
      .buttonStyle(.plain)
      .pointingHandCursor()
      // Escape closes it too.
      .keyboardShortcut(.cancelAction)
    }
  }
}
