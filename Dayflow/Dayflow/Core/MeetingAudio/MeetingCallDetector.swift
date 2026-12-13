//
//  MeetingCallDetector.swift
//  Dayflow
//
//  Decides when a call is happening. Pure state: the controller feeds it a
//  snapshot every few seconds and starts or stops capture on its answer.
//
//  A call starts when another app is using the microphone while a call app
//  (Zoom, Teams, FaceTime, Webex, Slack huddles, or a Google Meet / Teams tab
//  in a browser) is in front. It keeps going while the microphone stays in
//  use, even if the user switches to another app, and ends after the
//  microphone has been idle for `endGrace`.
//

import Foundation

struct MeetingCallSnapshot: Equatable {
  var frontmostBundleID: String?
  /// The front window's title, used to spot browser-based calls.
  var frontmostWindowTitle: String?
  /// Whether an app other than Dayflow is capturing from the microphone.
  var microphoneInUseByOthers: Bool
  var now: Date
}

struct MeetingCallDetector {
  enum Decision: Equatable {
    case idle
    case start(source: String)
    case continueCall
    case stop
  }

  static let callApps: [String: String] = [
    "us.zoom.xos": "Zoom",
    "com.microsoft.teams": "Microsoft Teams",
    "com.microsoft.teams2": "Microsoft Teams",
    "com.apple.FaceTime": "FaceTime",
    "com.cisco.webexmeetingsapp": "Webex",
    "Cisco-Systems.Spark": "Webex",
    "com.tinyspeck.slackmacgap": "Slack",
    "com.hnc.Discord": "Discord",
    "com.skype.skype": "Skype",
  ]

  static let browsers: Set<String> = [
    "com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac", "org.mozilla.firefox",
    "company.thebrowser.Browser", "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
  ]

  /// Window-title fragments for calls that run in a browser tab.
  static let browserCallTitles: [(fragment: String, source: String)] = [
    ("Meet - ", "Google Meet"),
    ("Google Meet", "Google Meet"),
    ("| Microsoft Teams", "Microsoft Teams"),
    ("Zoom Meeting", "Zoom"),
    ("Webex", "Webex"),
  ]

  var endGrace: TimeInterval = 30
  private(set) var activeSource: String?
  private var micIdleSince: Date?

  var isInCall: Bool { activeSource != nil }

  /// The call app in front, if any.
  static func callSource(bundleID: String?, windowTitle: String?) -> String? {
    guard let bundleID else { return nil }
    if let app = callApps[bundleID] { return app }
    guard browsers.contains(bundleID), let windowTitle else { return nil }
    return browserCallTitles.first { windowTitle.localizedCaseInsensitiveContains($0.fragment) }?
      .source
  }

  mutating func update(_ snapshot: MeetingCallSnapshot) -> Decision {
    if activeSource == nil {
      guard snapshot.microphoneInUseByOthers,
        let source = Self.callSource(
          bundleID: snapshot.frontmostBundleID, windowTitle: snapshot.frontmostWindowTitle)
      else { return .idle }
      activeSource = source
      micIdleSince = nil
      return .start(source: source)
    }

    if snapshot.microphoneInUseByOthers {
      micIdleSince = nil
      return .continueCall
    }
    let idleSince = micIdleSince ?? snapshot.now
    micIdleSince = idleSince
    if snapshot.now.timeIntervalSince(idleSince) >= endGrace {
      reset()
      return .stop
    }
    return .continueCall
  }

  mutating func reset() {
    activeSource = nil
    micIdleSince = nil
  }
}
