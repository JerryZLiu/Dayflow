//
//  WhatsNewView.swift
//  Dayflow
//
//  Displays release highlights after app updates
//

import AppKit
import SwiftUI
import WebKit

// MARK: - Release Notes Data Structure

struct ReleaseNoteCTA {
  let title: String
  let description: String
  let buttonTitle: String
  let url: String
}

/// Asks the user to star Dayflow on GitHub. Stars in place through `gh` when it's
/// installed and logged in, otherwise opens the repo in the browser.
struct ReleaseNoteGitHubStar {
  let title: String
  let description: String
}

struct ReleaseNoteSocialPreview {
  let authorName: String
  let authorHandle: String
  let dateText: String
  let body: String
  let url: String
}

struct ReleaseNote: Identifiable {
  let id = UUID()
  let version: String  // e.g. "2.0.1"
  let title: String  // e.g. "Timeline Improvements"
  let highlights: [String]  // Array of bullet points
  let socialPreview: ReleaseNoteSocialPreview?
  let previewIntro: String?
  let previewImageNames: [String]
  let cta: ReleaseNoteCTA?
  let githubStar: ReleaseNoteGitHubStar?

  // Helper to compare semantic versions
  var semanticVersion: [Int] {
    version.split(separator: ".").compactMap { Int($0) }
  }
}

// MARK: - What's New Configuration

enum WhatsNewConfiguration {
  private static let seenKey = "lastSeenWhatsNewVersion"

  /// Override with the specific release number you want to show.
  private static let versionOverride: String? = "2.9.0"

  /// Update this content before shipping each release. Return nil to disable the modal entirely.
  static var configuredRelease: ReleaseNote? {
    ReleaseNote(
      version: targetVersion,
      title: String(localized: "Big privacy advancements for Dayflow"),
      highlights: [
        String(
          localized:
            "We custom trained a machine learning model that runs ultra efficiently on your Mac and hides passwords, API keys and card and bank details in your screenshots before anything is sent to your AI. Available on Pro and Plus: turn it on from the Privacy shield switch under your timeline."
        ),
        String(
          localized:
            "Dayflow can now leave out private browsing windows and automatically screen out banking, health, government and tax, dating and other sensitive sites, plus any sites you add. Set it up in Settings › Privacy."
        ),
        String(
          localized:
            "We're testing a new morning brief: each day it picks the few things that will move your goals forward the most and can hand them to your AI agents to get started. Want early access? Message us from the Support tab."
        ),
      ],
      socialPreview: nil,
      previewIntro: nil,
      previewImageNames: [],
      cta: nil,
      githubStar: nil
    )
  }

  /// Returns the configured release when it matches the app version and hasn't been shown yet.
  static func pendingReleaseForCurrentBuild() -> ReleaseNote? {
    guard let release = configuredRelease else { return nil }
    guard isVersion(release.version, lessThanOrEqualTo: currentAppVersion) else { return nil }
    let defaults = UserDefaults.standard
    let lastSeen = defaults.string(forKey: seenKey)

    // First run: seed seen version so new installs skip the modal until next upgrade.
    if lastSeen == nil || lastSeen?.isEmpty == true {
      defaults.set(release.version, forKey: seenKey)
      return nil
    }

    return lastSeen == release.version ? nil : release
  }

  /// Returns the latest configured release, regardless of the running app version.
  static func latestRelease() -> ReleaseNote? {
    configuredRelease
  }

  static func markReleaseAsSeen(version: String) {
    UserDefaults.standard.set(version, forKey: seenKey)
  }

  private static var targetVersion: String {
    versionOverride ?? currentAppVersion
  }

  private static var currentAppVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
  }

  /// Compare two semantic version strings. Returns true if lhs <= rhs.
  private static func isVersion(_ lhs: String, lessThanOrEqualTo rhs: String) -> Bool {
    let lhsParts = lhs.split(separator: ".").compactMap { Int($0) }
    let rhsParts = rhs.split(separator: ".").compactMap { Int($0) }

    for i in 0..<max(lhsParts.count, rhsParts.count) {
      let lhsVal = i < lhsParts.count ? lhsParts[i] : 0
      let rhsVal = i < rhsParts.count ? rhsParts[i] : 0
      if lhsVal < rhsVal { return true }
      if lhsVal > rhsVal { return false }
    }
    return true  // equal
  }
}

// MARK: - What's New View

struct WhatsNewView: View {
  let releaseNote: ReleaseNote
  let onDismiss: () -> Void

  @Environment(\.openURL) private var openURL
  @State private var tweetEmbedState: TweetEmbedState = .loading
  @State private var tweetEmbedHeight: CGFloat = 0
  @State private var githubStarState: GitHubStarState = .checking

  private enum GitHubStarState {
    case checking
    /// `gh` isn't usable; the button opens the repo in the browser.
    case browser
    case readyToStar
    case starring
    case starred
  }

  private enum TweetEmbedState {
    case loading
    case ready
    case failed
  }

  private let bottomAnchorID = "whats_new_bottom_anchor"

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 6) {
            Text("What's New in \(releaseNote.version) 🎉")
              .font(.custom("InstrumentSerif-Regular", size: 32))
              .foregroundColor(.black.opacity(0.9))

            Text(releaseNote.title)
              .font(.custom("Figtree", size: 17))
              .fontWeight(.semibold)
              .foregroundColor(.black.opacity(0.78))
              .fixedSize(horizontal: false, vertical: true)
          }

          Spacer()

          Button(action: dismiss) {
            Image(systemName: "xmark")
              .font(.system(size: 13, weight: .semibold))
              .padding(8)
              .background(Color.black.opacity(0.05))
              .clipShape(Circle())
          }
          .buttonStyle(PlainButtonStyle())
          .pointingHandCursor()
          .accessibilityLabel("Close")
          .keyboardShortcut(.cancelAction)
        }

        if let githubStar = releaseNote.githubStar {
          githubStarSection(githubStar)
        }

        if !releaseNote.highlights.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(releaseNote.highlights.enumerated()), id: \.offset) { _, highlight in
              HStack(alignment: .top, spacing: 12) {
                Circle()
                  .fill(Color(red: 0.25, green: 0.17, blue: 0).opacity(0.6))
                  .frame(width: 6, height: 6)
                  .padding(.top, 7)

                Text(highlight)
                  .font(.custom("Figtree", size: 15))
                  .foregroundColor(.black.opacity(0.75))
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        }

        if let socialPreview = releaseNote.socialPreview {
          socialPreviewSection(socialPreview)
        }

        if let previewIntro = releaseNote.previewIntro,
          previewIntro.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        {
          Text(previewIntro)
            .font(.custom("Figtree", size: 14))
            .foregroundColor(.black.opacity(0.72))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
        }

        if !releaseNote.previewImageNames.isEmpty {
          VStack(spacing: 16) {
            ForEach(releaseNote.previewImageNames, id: \.self) { imageName in
              Image(imageName)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .background(
                  RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(red: 0.985, green: 0.985, blue: 0.985))
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                  RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )
            }
          }
          // Let previews use more horizontal space than text for better readability.
          .padding(.top, 6)
          .padding(.horizontal, -36)
        }

        if let cta = releaseNote.cta {
          ctaSection(cta)
        }

        Color.clear
          .frame(height: 1)
          .id(bottomAnchorID)
      }
      .padding(.horizontal, 44)
      .padding(.vertical, 36)
    }
    .frame(maxHeight: 760)
    .frame(width: 780)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(Color.white)
        .shadow(color: Color.black.opacity(0.25), radius: 40, x: 0, y: 20)
    )
    .task {
      guard releaseNote.githubStar != nil else { return }
      await checkGitHubStarStatus()
    }
    .environment(\.colorScheme, .light)
    .preferredColorScheme(.light)
  }

  private func dismiss() {
    onDismiss()
  }

  private func ctaSection(_ cta: ReleaseNoteCTA) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(cta.title)
        .font(.custom("Figtree", size: 16))
        .fontWeight(.bold)
        .foregroundColor(.black.opacity(0.86))

      Text(cta.description)
        .font(.custom("Figtree", size: 14))
        .foregroundColor(.black.opacity(0.75))
        .fixedSize(horizontal: false, vertical: true)

      DayflowSurfaceButton(
        action: { openCTA(cta) },
        content: {
          HStack(spacing: 8) {
            Image(systemName: "calendar")
              .font(.system(size: 12, weight: .semibold))
            Text(cta.buttonTitle)
              .font(.custom("Figtree", size: 14))
              .fontWeight(.semibold)
          }
        },
        background: Color(red: 0.25, green: 0.17, blue: 0),
        foreground: .white,
        borderColor: .clear,
        cornerRadius: 8,
        horizontalPadding: 16,
        verticalPadding: 10,
        showOverlayStroke: true
      )
      .pointingHandCursor()
    }
    .padding(.top, 6)
  }

  // MARK: - GitHub star prompt

  /// Hidden once we know the user already starred the repo; nothing to ask for.
  @ViewBuilder
  private func githubStarSection(_ prompt: ReleaseNoteGitHubStar) -> some View {
    if githubStarState != .checking && githubStarState != .starred {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: 14) {
          Image(systemName: "star.fill")
            .font(.system(size: 22, weight: .semibold))
            .foregroundColor(Color(red: 0.25, green: 0.17, blue: 0))
            .padding(.top, 2)

          VStack(alignment: .leading, spacing: 6) {
            Text(prompt.title)
              .font(.custom("InstrumentSerif-Regular", size: 26))
              .foregroundColor(.black.opacity(0.9))

            Text(prompt.description)
              .font(.custom("Figtree", size: 15))
              .foregroundColor(.black.opacity(0.72))
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        if githubStarState == .starred {
          Label("Starred. Thank you!", systemImage: "checkmark.circle.fill")
            .font(.custom("Figtree", size: 16))
            .fontWeight(.semibold)
            .foregroundColor(Color(red: 0.25, green: 0.17, blue: 0))
        } else {
          DayflowSurfaceButton(
            action: handleGitHubStarTap,
            content: {
              HStack(spacing: 10) {
                Image(systemName: "star.fill")
                  .font(.system(size: 14, weight: .semibold))
                Text(
                  githubStarState == .starring
                    ? String(localized: "Starring...") : String(localized: "Star on GitHub")
                )
                .font(.custom("Figtree", size: 16))
                .fontWeight(.semibold)
              }
            },
            background: Color(red: 0.25, green: 0.17, blue: 0),
            foreground: .white,
            borderColor: .clear,
            cornerRadius: 10,
            horizontalPadding: 22,
            verticalPadding: 13,
            showOverlayStroke: true
          )
          .disabled(githubStarState == .starring)
          .opacity(githubStarState == .starring ? 0.72 : 1)
          .pointingHandCursor()
        }
      }
      .padding(22)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(Color(red: 0.985, green: 0.975, blue: 0.955))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .stroke(Color(red: 0.25, green: 0.17, blue: 0).opacity(0.14), lineWidth: 1)
      )
      .padding(.top, 8)
    }
  }

  private func checkGitHubStarStatus() async {
    let check = await Task.detached(priority: .utility) {
      GitHubStarPrompt.check()
    }.value

    let status: GitHubStarStatus =
      check.starredByRepo[GitHubStarPrompt.primaryRepoName] == true ? .starred : check.status
    switch status {
    case .starred:
      githubStarState = .starred
      GitHubStarPromptState.markDone()
    case .notStarred:
      githubStarState = .readyToStar
    case .unavailable:
      githubStarState = .browser
    }
  }

  private func handleGitHubStarTap() {
    switch githubStarState {
    case .readyToStar:
      // Any click ends the recurring star reminder.
      GitHubStarPromptState.markDone()
      starViaGitHubCLI()
    case .browser:
      GitHubStarPromptState.markDone()
      openGitHubRepoInBrowser()
    case .checking, .starring, .starred:
      break
    }
  }

  private func starViaGitHubCLI() {
    githubStarState = .starring

    Task {
      let result = await Task.detached(priority: .userInitiated) {
        GitHubStarPrompt.starAll()
      }.value

      if result.primaryStarred {
        githubStarState = .starred
      } else {
        // The click shouldn't be wasted: fall back to the browser.
        githubStarState = .browser
        openGitHubRepoInBrowser()
      }
    }
  }

  private func openGitHubRepoInBrowser() {
    openURL(GitHubStarPrompt.primaryRepoURL)
  }

  /// Shows the live X embed, with the hand-drawn card as a fallback if the
  /// widget can't load (offline, script blocked, or 10s timeout).
  @ViewBuilder
  private func socialPreviewSection(_ preview: ReleaseNoteSocialPreview) -> some View {
    if tweetEmbedState == .failed {
      socialPreviewCard(preview)
    } else {
      ZStack(alignment: .topLeading) {
        TweetEmbedWebView(
          tweetURL: preview.url,
          onEvent: handleTweetEmbedEvent
        )
        .frame(height: tweetEmbedState == .ready ? tweetEmbedHeight : 220)
        .opacity(tweetEmbedState == .ready ? 1 : 0)

        if tweetEmbedState == .loading {
          tweetEmbedPlaceholder
        }
      }
      .animation(.easeInOut(duration: 0.25), value: tweetEmbedHeight)
      .animation(.easeInOut(duration: 0.25), value: tweetEmbedState == .ready)
      .task {
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        if tweetEmbedState == .loading {
          tweetEmbedState = .failed
        }
      }
    }
  }

  private var tweetEmbedPlaceholder: some View {
    RoundedRectangle(cornerRadius: 12, style: .continuous)
      .fill(Color(red: 0.985, green: 0.982, blue: 0.972))
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .stroke(Color.black.opacity(0.08), lineWidth: 1)
      )
      .overlay(
        ProgressView()
          .controlSize(.small)
      )
      .frame(height: 220)
  }

  private func handleTweetEmbedEvent(_ event: TweetEmbedWebView.Event) {
    switch event {
    case .rendered(let height):
      if height > 0 {
        tweetEmbedHeight = height
      }
      tweetEmbedState = .ready
    case .heightChanged(let height):
      if tweetEmbedState == .ready && height > 0 {
        tweetEmbedHeight = height
      }
    case .failed:
      if tweetEmbedState != .ready {
        tweetEmbedState = .failed
      }
    case .openLink(let url):
      openURL(url)
    }
  }

  private func socialPreviewCard(_ preview: ReleaseNoteSocialPreview) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .center, spacing: 10) {
        Text("J")
          .font(.custom("Figtree", size: 16))
          .fontWeight(.bold)
          .foregroundColor(.white)
          .frame(width: 36, height: 36)
          .background(
            Circle()
              .fill(Color(red: 0.25, green: 0.17, blue: 0))
          )

        VStack(alignment: .leading, spacing: 2) {
          Text(preview.authorName)
            .font(.custom("Figtree", size: 14))
            .fontWeight(.semibold)
            .foregroundColor(.black.opacity(0.86))

          Text("\(preview.authorHandle) - \(preview.dateText)")
            .font(.custom("Figtree", size: 13))
            .foregroundColor(.black.opacity(0.48))
        }

        Spacer()
      }

      Text(preview.body)
        .font(.custom("Figtree", size: 15))
        .foregroundColor(.black.opacity(0.78))
        .fixedSize(horizontal: false, vertical: true)

      Button(action: { openSocialPreview(preview) }) {
        HStack(spacing: 6) {
          Text("View on X")
            .font(.custom("Figtree", size: 14))
            .fontWeight(.semibold)
          Image(systemName: "arrow.up.right")
            .font(.system(size: 11, weight: .semibold))
        }
        .foregroundColor(Color(red: 0.25, green: 0.17, blue: 0))
      }
      .buttonStyle(.plain)
      .pointingHandCursor()
    }
    .padding(16)
    .background(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color(red: 0.985, green: 0.982, blue: 0.972))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.black.opacity(0.08), lineWidth: 1)
    )
    .padding(.top, 2)
  }

  private func openSocialPreview(_ preview: ReleaseNoteSocialPreview) {
    guard let url = URL(string: preview.url) else { return }
    openURL(url)
  }

  private func openCTA(_ cta: ReleaseNoteCTA) {
    guard let url = URL(string: cta.url) else { return }
    openURL(url)
  }
}

// MARK: - Tweet Embed

/// Renders X's official embed widget for a single tweet and reports lifecycle
/// events (rendered, height changes, failures, link clicks) back to SwiftUI.
private struct TweetEmbedWebView: NSViewRepresentable {
  enum Event {
    case rendered(CGFloat)
    case heightChanged(CGFloat)
    case failed
    case openLink(URL)
  }

  let tweetURL: String
  let onEvent: (Event) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onEvent: onEvent)
  }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.userContentController.add(context.coordinator, name: "embed")

    let webView = WheelPassthroughWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator
    webView.uiDelegate = context.coordinator
    webView.loadHTMLString(
      Self.embedHTML(tweetURL: tweetURL),
      baseURL: URL(string: "https://twitter.com")
    )
    return webView
  }

  func updateNSView(_ nsView: WKWebView, context: Context) {}

  static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
    nsView.configuration.userContentController.removeScriptMessageHandler(forName: "embed")
    nsView.navigationDelegate = nil
    nsView.uiDelegate = nil
  }

  private static func embedHTML(tweetURL: String) -> String {
    // widgets.js only reliably recognizes twitter.com URLs in the blockquote.
    let normalizedURL = tweetURL.replacingOccurrences(
      of: "://x.com/", with: "://twitter.com/")
    return """
      <!doctype html>
      <html>
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <style>
        html, body { margin: 0; padding: 0; background: #FFFFFF; overflow: hidden; }
        .twitter-tweet { margin: 0 !important; }
      </style>
      </head>
      <body>
      <blockquote class="twitter-tweet" data-dnt="true" data-theme="light">
        <a href="\(normalizedURL)"></a>
      </blockquote>
      <script>
        function post(message) {
          window.webkit.messageHandlers.embed.postMessage(message);
        }
        function reportFailure() {
          post({ event: "failed" });
        }
        function onWidgetsLoaded() {
          twttr.ready(function (twitter) {
            twitter.events.bind("rendered", function () {
              post({ event: "rendered", height: document.body.scrollHeight });
            });
          });
        }
        new ResizeObserver(function () {
          post({ event: "height", height: document.body.scrollHeight });
        }).observe(document.body);
      </script>
      <script src="https://platform.twitter.com/widgets.js"
              onload="onWidgetsLoaded()" onerror="reportFailure()"></script>
      </body>
      </html>
      """
  }

  final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    private let onEvent: (Event) -> Void

    init(onEvent: @escaping (Event) -> Void) {
      self.onEvent = onEvent
    }

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      guard message.name == "embed",
        let body = message.body as? [String: Any],
        let event = body["event"] as? String
      else { return }

      let height = (body["height"] as? Double).map { CGFloat($0) } ?? 0

      switch event {
      case "rendered":
        onEvent(.rendered(height))
      case "height":
        onEvent(.heightChanged(height))
      case "failed":
        onEvent(.failed)
      default:
        break
      }
    }

    // Any link the user clicks inside the embed opens in the real browser.
    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationAction: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      if navigationAction.navigationType == .linkActivated,
        let url = navigationAction.request.url
      {
        decisionHandler(.cancel)
        onEvent(.openLink(url))
        return
      }
      decisionHandler(.allow)
    }

    // The widget's action buttons (like, repost) open popups — send those to
    // the browser too instead of spawning a webview window.
    func webView(
      _ webView: WKWebView,
      createWebViewWith configuration: WKWebViewConfiguration,
      for navigationAction: WKNavigationAction,
      windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      if let url = navigationAction.request.url {
        onEvent(.openLink(url))
      }
      return nil
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      onEvent(.failed)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      onEvent(.failed)
    }
  }
}

/// The embed never scrolls internally (its height always matches its content),
/// so forward wheel events to the modal's ScrollView instead of swallowing them.
private final class WheelPassthroughWebView: WKWebView {
  override func scrollWheel(with event: NSEvent) {
    nextResponder?.scrollWheel(with: event)
  }
}

// MARK: - Preview

struct WhatsNewView_Previews: PreviewProvider {
  static var previews: some View {
    Group {
      if let note = WhatsNewConfiguration.configuredRelease {
        WhatsNewView(
          releaseNote: note,
          onDismiss: { print("Dismissed") }
        )
        .frame(width: 1200, height: 800)
      } else {
        Text("Configure WhatsNewConfiguration.configuredRelease to preview.")
          .frame(width: 780, height: 400)
      }
    }
  }
}
