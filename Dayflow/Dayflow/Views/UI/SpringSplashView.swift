//
//  SpringSplashView.swift
//  Dayflow
//
//  A one-time card that introduces Spring (Dayflow for Slack) and offers a 15-minute setup
//  call with Jerry. It goes to people who have the Slack app installed and use Claude or
//  ChatGPT (Codex) as a Dayflow provider, since Spring needs both. AppRootView decides when
//  it's safe to show; this file holds who qualifies, whether they've seen it, the card, and
//  the in-app booking page the card opens.
//
//  The card's header uses Spring's own look: the sky video (SpringSplashSky.mp4, cropped
//  from SlackBot's onboarding background) behind the animated wordmark
//  (SpringLogoAnimation.html, a trimmed copy of SlackBot's spring-logo-v6.html).
//

import AVFoundation
import AppKit
import SwiftUI
import WebKit

enum SpringSplash {
  /// Jerry's "Onboarding - Dayflow" Cal.com event, opened inside Dayflow.
  static let bookingURL = URL(string: "https://cal.com/jerry-liu/secret")!

  /// Sent with every splash event, so this card's numbers stay apart from the first
  /// version's ("Get early access"), which shipped in 2.9.9.
  static let analyticsVariant = "book_call"

  private static let slackBundleID = "com.tinyspeck.slackmacgap"
  /// The first card (2.9.9) used "springSplashSeen". This card has its own key so people
  /// who answered that one still get the booking offer once.
  private static let seenKey = "springBookingCardSeen"

  /// Set when the person picks "Pick a time" or "Not now", so a card hidden behind the
  /// launch video or closed by quitting the app still shows next time.
  static var hasBeenSeen: Bool {
    UserDefaults.standard.bool(forKey: seenKey)
  }

  static func markSeen() {
    UserDefaults.standard.set(true, forKey: seenKey)
  }

  private static let remindAtKey = "springBookingCardRemindAt"
  private static let remindDelay: TimeInterval = 24 * 60 * 60

  /// "Remind me later" hides the card for 24 hours without marking it seen.
  static func remindLater() {
    UserDefaults.standard.set(Date().addingTimeInterval(remindDelay), forKey: remindAtKey)
  }

  static var isWaitingToRemind: Bool {
    guard let remindAt = UserDefaults.standard.object(forKey: remindAtKey) as? Date else {
      return false
    }
    return Date() < remindAt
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

  /// PostHog flag that decides how many people see the card: set its rollout
  /// percentage in PostHog. Nobody sees it while the flag is missing, off, hasn't
  /// loaded yet, or analytics is turned off. The first card (2.9.9) reads its own
  /// flag, "spring-splash", so the two rollouts are set separately.
  static let rolloutFlagKey = "spring-booking-card"

  static var isInRollout: Bool {
    (AnalyticsService.shared.featureFlagValue(rolloutFlagKey) as? Bool) == true
  }

  /// Everything but the flag: hasn't seen it, isn't waiting out a "Remind me later",
  /// has Slack, and uses Claude or ChatGPT.
  static var couldSee: Bool {
    !hasBeenSeen && !isWaitingToRemind && chatProvider != nil && isSlackInstalled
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

/// Spring's colors and fonts, from SlackBot's onboarding. All its text is English only,
/// on purpose, so it's written verbatim and never translated. The card stays light in dark
/// mode, like What's New, because it's Spring's look rather than Dayflow's.
private enum SpringStyle {
  static let blue = Color(hex: "2481F4")
  static let blueHover = Color(hex: "1C76EA")
  static let blueShadow = Color(red: 18 / 255, green: 68 / 255, blue: 148 / 255)
  static let title = Color(hex: "262A33")
  static let body = Color(hex: "6A6F7A")
  static let caption = Color(hex: "8A8F99")
  static let link = Color(hex: "7E8490")
  static let linkHover = Color(hex: "4A505C")
  static let divider = Color.black.opacity(0.07)

  static func heavy(_ size: CGFloat) -> Font { .custom("Avenir-Heavy", size: size) }
  static func medium(_ size: CGFloat) -> Font { .custom("Avenir-Medium", size: size) }
  static func roman(_ size: CGFloat) -> Font { .custom("Avenir-Roman", size: size) }
}

/// The Spring card, or the booking page once they ask for a call, over a light tint so
/// Dayflow stays visible behind it. Records what they pick and calls `onClose` when done.
struct SpringSplashOverlay: View {
  @Environment(\.dayflowTheme) private var theme
  let onClose: () -> Void

  @State private var isBooking = false
  @State private var didBook = false

  var body: some View {
    ZStack {
      theme.sheetOverlay
        .ignoresSafeArea()
        // Clicks on the backdrop don't reach the app underneath.
        .contentShape(Rectangle())
        .onTapGesture {}

      if isBooking {
        SpringBookingPanel(
          didBook: didBook,
          onBooked: callBooked,
          onClose: closeBooking
        )
        .transition(.opacity)
      } else {
        SpringSplashCard(onBook: bookCall, onRemindLater: remindLater, onNotNow: notNow)
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func bookCall() {
    SpringSplash.markSeen()
    capture("spring_splash_clicked", ["target": "book_call"])
    withAnimation(.easeOut(duration: 0.25)) {
      isBooking = true
    }
  }

  private func remindLater() {
    SpringSplash.remindLater()
    capture("spring_splash_remind_later")
    onClose()
  }

  private func notNow() {
    SpringSplash.markSeen()
    capture("spring_splash_dismissed")
    onClose()
  }

  private func callBooked() {
    guard !didBook else { return }
    didBook = true
    capture("spring_call_booked")
  }

  private func closeBooking() {
    capture("spring_booking_closed", ["booked": didBook])
    onClose()
  }

  private func capture(_ event: String, _ properties: [String: Any] = [:]) {
    var properties = properties
    properties["variant"] = SpringSplash.analyticsVariant
    AnalyticsService.shared.capture(event, properties)
  }
}

// MARK: - Card

private struct SpringSplashCard: View {
  @Environment(\.dayflowTheme) private var theme
  let onBook: () -> Void
  let onRemindLater: () -> Void
  let onNotNow: () -> Void
  @State private var isVisible = false

  private static let width: CGFloat = 420
  private static let skyHeight: CGFloat = 230
  private static let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

  var body: some View {
    VStack(spacing: 0) {
      sky

      VStack(spacing: 0) {
        Text(verbatim: "A team just for you, in Slack")
          .font(SpringStyle.heavy(21))
          .tracking(-0.42)
          .foregroundStyle(SpringStyle.title)

        Text(
          verbatim:
            "Spring is our new assistant in Slack. It takes tasks you'd hand a coworker and drafts your replies in your voice. Grab 15 minutes and we'll get it running on your Mac together."
        )
        .font(SpringStyle.roman(14.5))
        .lineSpacing(2)
        .foregroundStyle(SpringStyle.body)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)

        SpringPillButton(title: "Pick a time", action: onBook)
          .padding(.top, 22)

        Text(verbatim: "The first 25 people we onboard will get\n3 months of Spring for free!")
          .font(SpringStyle.roman(12.5))
          .lineSpacing(1)
          .foregroundStyle(SpringStyle.caption)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 9)

        HStack(spacing: 28) {
          SpringLinkButton(title: "Remind me later", action: onRemindLater)
            // Escape snoozes it too, rather than turning it off for good.
            .keyboardShortcut(.cancelAction)
          SpringLinkButton(title: "Not now", action: onNotNow)
        }
        .padding(.top, 18)
      }
      .multilineTextAlignment(.center)
      .padding(.top, 26)
      .padding(.horizontal, 34)
      .padding(.bottom, 22)
    }
    .frame(width: Self.width)
    .background(Color.white)
    .clipShape(Self.shape)
    .shadow(
      color: theme.isDark ? Color.black.opacity(0.5) : Color(hex: "6E5A50").opacity(0.28),
      radius: 40, x: 0, y: 30
    )
    .shadow(
      color: theme.isDark ? Color.black.opacity(0.25) : Color(hex: "6E5A50").opacity(0.12),
      radius: 12, x: 0, y: 8
    )
    // Opacity and a small rise rather than a scale, since the sky and logo are AppKit views.
    .opacity(isVisible ? 1 : 0)
    .offset(y: isVisible ? 0 : 8)
    .onAppear {
      withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
        isVisible = true
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: "Introducing Spring"))
  }

  /// The looping sky with the "spring" wordmark writing itself in on top.
  private var sky: some View {
    ZStack {
      SpringSkyBackground()
      SpringLogo()
    }
    .frame(width: Self.width, height: Self.skyHeight)
    .clipped()
    .accessibilityElement(children: .ignore)
    // Verbatim so translations never turn the product name into the season.
    .accessibilityLabel(Text(verbatim: "Spring"))
  }
}

/// Spring's blue pill button, full width.
private struct SpringPillButton: View {
  let title: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(SpringStyle.roman(16))
        .tracking(-0.48)
        .foregroundStyle(Color.white)
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .background(Capsule().fill(isHovered ? SpringStyle.blueHover : SpringStyle.blue))
        .shadow(
          color: SpringStyle.blueShadow.opacity(isHovered ? 0.34 : 0.22),
          radius: isHovered ? 6 : 4, x: 0, y: isHovered ? 4 : 3
        )
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .pointingHandCursor()
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.15)) {
        isHovered = hovering
      }
    }
  }
}

/// A quiet text button, like "Not now".
private struct SpringLinkButton: View {
  let title: String
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(SpringStyle.medium(13))
        .foregroundStyle(isHovered ? SpringStyle.linkHover : SpringStyle.link)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .pointingHandCursor()
    .onHover { isHovered = $0 }
  }
}

// MARK: - Sky and wordmark

/// Plays the sky loop, with its first frame shown until the video is ready and whenever
/// Reduce Motion is on.
private struct SpringSkyBackground: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase

  @State private var player: AVQueuePlayer?
  @State private var looper: AVPlayerLooper?
  @State private var isVideoReady = false

  var body: some View {
    ZStack {
      Image("SpringSplashSky")
        .resizable()
        .scaledToFill()

      if let player {
        WhiteBGVideoPlayer(
          player: player,
          videoGravity: .resizeAspectFill,
          backgroundColor: .clear,
          onReadyForDisplay: { ready in
            DispatchQueue.main.async { isVideoReady = ready }
          }
        )
        .opacity(isVideoReady && !reduceMotion ? 1 : 0)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onAppear(perform: updatePlayback)
    .onChange(of: reduceMotion) { updatePlayback() }
    .onChange(of: scenePhase) { updatePlayback() }
    .onDisappear {
      player?.pause()
      looper?.disableLooping()
      player?.removeAllItems()
      looper = nil
      player = nil
      isVideoReady = false
    }
  }

  private func updatePlayback() {
    guard !reduceMotion, scenePhase == .active else {
      player?.pause()
      return
    }

    if player == nil,
      let url = Bundle.main.url(forResource: "SpringSplashSky", withExtension: "mp4")
    {
      let queue = AVQueuePlayer()
      queue.isMuted = true
      queue.preventsDisplaySleepDuringVideoPlayback = false
      looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
      player = queue
    }
    player?.play()
  }
}

/// The white "spring" wordmark, writing itself in on a loop; with Reduce Motion on it
/// shows the finished wordmark and stays still.
private struct SpringLogo: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if let pageURL = SpringLogoWebView.pageURL {
      SpringLogoWebView(pageURL: pageURL, plays: !reduceMotion)
        .allowsHitTesting(false)
    } else {
      Text(verbatim: "spring")
        .font(SpringStyle.heavy(56))
        .tracking(-1.5)
        .foregroundStyle(Color.white)
        .offset(y: -9)
    }
  }
}

/// Hosts SpringLogoAnimation.html on a transparent background. The page is cropped to the
/// 420 × 230 sky, so the web view fills it exactly.
private struct SpringLogoWebView: NSViewRepresentable {
  static var pageURL: URL? {
    Bundle.main.url(forResource: "SpringLogoAnimation", withExtension: "html")
  }

  let pageURL: URL
  let plays: Bool

  func makeNSView(context: Context) -> WKWebView {
    let webView = ClickThroughWebView(frame: .zero, configuration: WKWebViewConfiguration())
    webView.setValue(false, forKey: "drawsBackground")
    webView.underPageBackgroundColor = .clear

    // "capture" makes the page wait, then start the logo from its last script; without
    // "loop=0" it replays after a short hold, for as long as the card is open. "t=8"
    // draws the finished logo with nothing animating.
    var components = URLComponents(url: pageURL, resolvingAgainstBaseURL: false)
    components?.queryItems =
      plays
      ? [
        URLQueryItem(name: "bg", value: "photo"),
        URLQueryItem(name: "capture", value: "1"),
      ]
      : [
        URLQueryItem(name: "bg", value: "photo"),
        URLQueryItem(name: "t", value: "8"),
      ]
    webView.loadFileURL(components?.url ?? pageURL, allowingReadAccessTo: pageURL)
    return webView
  }

  func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// Lets clicks through to the card, so the logo never takes focus or scrolls.
private final class ClickThroughWebView: WKWebView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }
}

// MARK: - Booking

/// Jerry's Cal.com page in a large panel, so people book without leaving Dayflow.
private struct SpringBookingPanel: View {
  let didBook: Bool
  let onBooked: () -> Void
  let onClose: () -> Void

  @State private var isLoading = true
  @State private var didFail = false

  private static let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

  var body: some View {
    GeometryReader { proxy in
      VStack(spacing: 0) {
        header

        Rectangle()
          .fill(SpringStyle.divider)
          .frame(height: 1)

        ZStack {
          SpringBookingWebView(
            url: SpringSplash.bookingURL,
            onLoaded: { isLoading = false },
            onFailed: {
              isLoading = false
              didFail = true
            },
            onBooked: onBooked
          )
          .opacity(didFail ? 0 : 1)

          if isLoading {
            ProgressView()
              .controlSize(.small)
          }

          if didFail {
            failureMessage
          }
        }
      }
      .frame(
        width: min(960, proxy.size.width - 64),
        height: min(700, proxy.size.height - 64)
      )
      .background(Color.white)
      .clipShape(Self.shape)
      .shadow(color: Color.black.opacity(0.22), radius: 30, x: 0, y: 16)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var header: some View {
    HStack(spacing: 20) {
      Group {
        if didBook {
          Text(verbatim: "You're booked. The invite is in your email.")
        } else {
          Text(verbatim: "Book your Spring setup call")
        }
      }
      .font(SpringStyle.heavy(16))
      .tracking(-0.3)
      .foregroundStyle(SpringStyle.title)

      Spacer(minLength: 0)

      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(SpringStyle.link)
          .frame(width: 28, height: 28)
          .background(Circle().fill(Color.black.opacity(0.05)))
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .pointingHandCursor()
      // Escape closes it too.
      .keyboardShortcut(.cancelAction)
      .accessibilityLabel(Text(verbatim: "Close"))
    }
    .padding(.horizontal, 20)
    .frame(height: 56)
  }

  private var failureMessage: some View {
    VStack(spacing: 14) {
      Text(verbatim: "The booking page didn't load.")
        .font(SpringStyle.roman(14.5))
        .foregroundStyle(SpringStyle.body)

      Button {
        NSWorkspace.shared.open(SpringSplash.bookingURL)
      } label: {
        Text(verbatim: "Open it in your browser")
          .font(SpringStyle.roman(15))
          .foregroundStyle(Color.white)
          .padding(.horizontal, 24)
          .frame(height: 40)
          .background(Capsule().fill(SpringStyle.blue))
      }
      .buttonStyle(.plain)
      .pointingHandCursor()
    }
  }
}

/// Shows the Cal.com booking page. Pages on cal.com stay in the panel; any other link opens
/// in the browser. Calls `onBooked` once Cal.com shows its booking confirmation.
private struct SpringBookingWebView: NSViewRepresentable {
  let url: URL
  let onLoaded: () -> Void
  let onFailed: () -> Void
  let onBooked: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onLoaded: onLoaded, onFailed: onFailed, onBooked: onBooked)
  }

  func makeNSView(context: Context) -> WKWebView {
    let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    webView.navigationDelegate = context.coordinator
    webView.uiDelegate = context.coordinator
    webView.allowsBackForwardNavigationGestures = false
    // The panel is always light, so keep Cal.com from switching to its dark theme.
    webView.appearance = NSAppearance(named: .aqua)
    context.coordinator.watchForBooking(in: webView)
    webView.load(URLRequest(url: url))
    return webView
  }

  func updateNSView(_ nsView: WKWebView, context: Context) {
    context.coordinator.onLoaded = onLoaded
    context.coordinator.onFailed = onFailed
    context.coordinator.onBooked = onBooked
  }

  static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
    coordinator.stopWatching()
    nsView.navigationDelegate = nil
    nsView.uiDelegate = nil
    nsView.stopLoading()
  }

  @MainActor
  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    var onLoaded: () -> Void
    var onFailed: () -> Void
    var onBooked: () -> Void
    private var urlObservation: NSKeyValueObservation?
    private var didReportBooking = false
    private var hasLoaded = false

    init(
      onLoaded: @escaping () -> Void,
      onFailed: @escaping () -> Void,
      onBooked: @escaping () -> Void
    ) {
      self.onLoaded = onLoaded
      self.onFailed = onFailed
      self.onBooked = onBooked
    }

    /// After a booking, Cal.com moves to cal.com/booking/<id> without loading a new
    /// page, so watch the web view's URL rather than its page loads.
    func watchForBooking(in webView: WKWebView) {
      urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, change in
        guard let url = change.newValue ?? nil else { return }
        Task { @MainActor [weak self] in
          self?.checkForBooking(url)
        }
      }
    }

    func stopWatching() {
      urlObservation?.invalidate()
      urlObservation = nil
    }

    private func checkForBooking(_ url: URL) {
      guard !didReportBooking, Self.isCalPage(url), url.path.hasPrefix("/booking/") else {
        return
      }
      didReportBooking = true
      onBooked()
    }

    private static func isCalPage(_ url: URL) -> Bool {
      guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
      return host == "cal.com" || host.hasSuffix(".cal.com")
    }

    // MARK: Navigation

    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationAction: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      // Frames inside the page (like a captcha) load as the page wants.
      guard navigationAction.targetFrame?.isMainFrame == true,
        let url = navigationAction.request.url
      else {
        decisionHandler(.allow)
        return
      }

      if Self.isCalPage(url) || url.scheme == "about" {
        decisionHandler(.allow)
      } else {
        decisionHandler(.cancel)
        NSWorkspace.shared.open(url)
      }
    }

    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationResponse: WKNavigationResponse,
      decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
      // Files the panel can't show, like a calendar invite, go to the browser.
      if navigationResponse.canShowMIMEType {
        decisionHandler(.allow)
        return
      }
      decisionHandler(.cancel)
      if let url = navigationResponse.response.url {
        NSWorkspace.shared.open(url)
      }
    }

    /// Links that open a new window, like "Add to Google Calendar", go to the browser.
    func webView(
      _ webView: WKWebView,
      createWebViewWith configuration: WKWebViewConfiguration,
      for navigationAction: WKNavigationAction,
      windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      if let url = navigationAction.request.url {
        NSWorkspace.shared.open(url)
      }
      return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      hasLoaded = true
      onLoaded()
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      reportFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      reportFailure(error)
    }

    private func reportFailure(_ error: Error) {
      let error = error as NSError
      // Loads we stopped ourselves, by sending a link or a file to the browser, aren't
      // failures: those end as "cancelled" or as WebKit's "frame load interrupted" (102).
      let isCancelled = error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
      let isInterrupted = error.domain == "WebKitErrorDomain" && error.code == 102
      // Once the page is up, a later failed load leaves it on screen.
      guard !isCancelled, !isInterrupted, !hasLoaded else { return }
      onFailed()
    }
  }
}
