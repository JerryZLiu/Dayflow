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
  static let autoSummarizeKey = "meetingAutoSummarize"
  static let defaultTemplateKey = "meetingSummaryTemplateId"
  static let keepRecordingsKey = "meetingKeepRecordings"
  static let chatTranscriptsKey = "meetingChatUsesTranscripts"
  static let didChange = Notification.Name("MeetingAudioPreferencesDidChange")

  static func keepsRecordings(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: keepRecordingsKey) as? Bool ?? true
  }

  /// Applies to new chunks; switching off does not erase existing recordings.
  static var keepRecordings: Bool {
    get { keepsRecordings() }
    set { UserDefaults.standard.set(newValue, forKey: keepRecordingsKey) }
  }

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

  /// Summarize each meeting with the configured AI provider when it ends.
  /// Off by default: it sends the transcript and notes to that provider.
  static var autoSummarize: Bool {
    get { UserDefaults.standard.bool(forKey: autoSummarizeKey) }
    set { UserDefaults.standard.set(newValue, forKey: autoSummarizeKey) }
  }

  /// Let Chat attach the notes, summary and transcript of the meetings a
  /// message asks about. Off by default: it sends that text to the chat
  /// provider.
  static var chatUsesTranscripts: Bool {
    get { UserDefaults.standard.bool(forKey: chatTranscriptsKey) }
    set { UserDefaults.standard.set(newValue, forKey: chatTranscriptsKey) }
  }

  /// The summary template new meetings use; nil lets the model pick sections.
  static var defaultTemplateId: String? {
    get { UserDefaults.standard.string(forKey: defaultTemplateKey) }
    set { UserDefaults.standard.set(newValue, forKey: defaultTemplateKey) }
  }
}
