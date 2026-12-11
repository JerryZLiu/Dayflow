//
//  MeetingAudioPreferences.swift
//  Dayflow
//

import Foundation

/// Meeting audio capture is strictly opt-in: off until the user turns it on
/// in Settings and grants the microphone and speech recognition permissions.
enum MeetingAudioPreferences {
  static let enabledKey = "meetingAudioCaptureEnabled"
  static let autoDetectKey = "meetingAudioAutoDetectCalls"
  static let didChange = Notification.Name("MeetingAudioPreferencesDidChange")

  /// Transcripts are deleted once the screenshots from the same time are
  /// gone, and never kept longer than this.
  static let maxRetention: TimeInterval = 7 * 24 * 60 * 60

  static var isEnabled: Bool {
    get { UserDefaults.standard.bool(forKey: enabledKey) }
    set {
      UserDefaults.standard.set(newValue, forKey: enabledKey)
      NotificationCenter.default.post(name: didChange, object: nil)
    }
  }

  /// Start and stop automatically when a call is detected. On by default
  /// once the feature itself is enabled.
  static var autoDetectCalls: Bool {
    get { UserDefaults.standard.object(forKey: autoDetectKey) as? Bool ?? true }
    set {
      UserDefaults.standard.set(newValue, forKey: autoDetectKey)
      NotificationCenter.default.post(name: didChange, object: nil)
    }
  }
}
