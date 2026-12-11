//
//  SettingsMeetingAudioSection.swift
//  Dayflow
//
//  Opt-in meeting transcription. Off by default; turning it on asks for the
//  microphone and speech recognition, one prompt each, and only stays on if
//  both are granted.
//

import SwiftUI

struct SettingsMeetingAudioSection: View {
  @ObservedObject private var controller = MeetingAudioController.shared
  @State private var isEnabled = MeetingAudioPreferences.isEnabled
  @State private var autoDetect = MeetingAudioPreferences.autoDetectCalls
  @State private var isRequesting = false
  @State private var permissionMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SettingsRow(
        label: String(localized: "Transcribe meetings on this Mac"),
        subtitle: String(
          localized:
            "Records your microphone and the call's audio while you're on a call, transcribes it with Apple's on-device speech recognition, and deletes the audio right after. Transcripts stay on your Mac and are added to the timeline cards for the same minutes."
        )
      ) {
        SettingsToggle(isOn: enabledBinding)
          .disabled(isRequesting)
      }

      if isEnabled {
        SettingsRow(
          label: String(localized: "Start automatically during calls"),
          subtitle: String(
            localized:
              "Starts when another app uses the microphone while Zoom, Teams, FaceTime, Webex, Slack or a Google Meet tab is in front, and stops when the microphone goes quiet. Only while Dayflow is recording."
          )
        ) {
          SettingsToggle(isOn: autoDetectBinding)
        }

        SettingsRow(
          label: controller.isCapturing
            ? String(localized: "Transcribing") + (controller.currentSource.map { " · " + $0 } ?? "")
            : String(localized: "Not transcribing"),
          subtitle: controller.lastError,
          showsDivider: false
        ) {
          SettingsSecondaryButton(
            title: controller.isCapturing
              ? String(localized: "Stop") : String(localized: "Start now"),
            systemImage: controller.isCapturing ? "stop.fill" : "mic.fill",
            action: controller.toggleManualCapture)
        }
      }

      if let permissionMessage {
        Text(permissionMessage)
          .font(.custom("Figtree", size: 12))
          .foregroundColor(SettingsStyle.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 8)
      }
    }
  }

  private var enabledBinding: Binding<Bool> {
    Binding(
      get: { isEnabled },
      set: { newValue in
        guard newValue else {
          isEnabled = false
          MeetingAudioPreferences.isEnabled = false
          AnalyticsService.shared.capture("meeting_transcription_toggled", ["enabled": false])
          return
        }
        isRequesting = true
        Task { @MainActor in
          let granted = await MeetingAudioController.requestPermissions()
          isRequesting = false
          if granted {
            permissionMessage = nil
            isEnabled = true
            MeetingAudioPreferences.isEnabled = true
            AnalyticsService.shared.capture("meeting_transcription_toggled", ["enabled": true])
          } else {
            isEnabled = false
            permissionMessage = String(
              localized:
                "Meeting transcription needs Microphone and Speech Recognition access. You can allow both in System Settings › Privacy & Security."
            )
          }
        }
      })
  }

  private var autoDetectBinding: Binding<Bool> {
    Binding(
      get: { autoDetect },
      set: { newValue in
        autoDetect = newValue
        MeetingAudioPreferences.autoDetectCalls = newValue
      })
  }
}
