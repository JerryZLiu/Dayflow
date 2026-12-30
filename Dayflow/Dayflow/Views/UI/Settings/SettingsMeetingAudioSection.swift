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
  @State private var provider = MeetingSpeechPreferences.provider()
  @State private var usesLLMEndpoint = MeetingSpeechPreferences.usesLLMEndpoint()
  @State private var sttBaseURL = MeetingSpeechPreferences.baseURL()
  @State private var sttModel = MeetingSpeechPreferences.model()
  @State private var sttKey = ""
  @State private var sttKeySaved = KeychainManager.shared.exists(
    for: MeetingSpeechPreferences.keychainProvider)
  @State private var autoSummarize = MeetingAudioPreferences.autoSummarize
  @State private var templateId = MeetingAudioPreferences.defaultTemplateId ?? ""
  @State private var chatUsesTranscripts = MeetingAudioPreferences.chatUsesTranscripts
  @State private var showsMeetings = false
  @State private var keepRecordings = MeetingAudioPreferences.keepRecordings

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SettingsRow(
        label: String(localized: "Transcribe meetings"),
        subtitle: enableSubtitle
      ) {
        SettingsToggle(isOn: enabledBinding)
          .disabled(isRequesting)
      }

      if isEnabled {
        SettingsRow(
          label: String(localized: "Keep meeting recordings"),
          subtitle: String(
            localized:
              "Stores compressed microphone and system audio on this Mac until you delete the meeting. Turning off deletes new chunks after transcription, including failures; existing recordings are kept.")
        ) {
          SettingsToggle(
            isOn: Binding(
              get: { keepRecordings },
              set: {
                keepRecordings = $0
                MeetingAudioPreferences.keepRecordings = $0
              }))
        }
        engineRows
        summaryRows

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
          subtitle: controller.lastError
        ) {
          SettingsSecondaryButton(
            title: controller.isCapturing
              ? String(localized: "Stop") : String(localized: "Start now"),
            systemImage: controller.isCapturing ? "stop.fill" : "mic.fill",
            action: controller.toggleManualCapture)
        }
      }

      SettingsRow(
        label: String(localized: "Meetings"),
        subtitle: String(
          localized: "Transcripts, notes and AI summaries of your recorded meetings."),
        showsDivider: false
      ) {
        SettingsSecondaryButton(
          title: String(localized: "Open meetings"), systemImage: "person.2.wave.2",
          action: { showsMeetings = true })
      }
      .sheet(isPresented: $showsMeetings) { MeetingsView() }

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
          let needsSpeech: Bool
          if case .onDevice = MeetingSpeechEngine.current() { needsSpeech = true } else { needsSpeech = false }
          let granted = await MeetingAudioController.requestPermissions(
            needsSpeechRecognition: needsSpeech)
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

  private var usesAPI: Bool { provider == .openAICompatible }

  private var enableSubtitle: String {
    let capture = usesAPI
      ? String(
        localized:
          "Records your microphone and the call's audio. Each 5-minute chunk is uploaded to the transcription endpoint below."
      )
      : String(
        localized:
          "Records your microphone and the call's audio and transcribes it with Apple's on-device speech recognition."
      )
    let retention = keepRecordings
      ? String(localized: "Recordings are stored on this Mac until you delete the meeting.")
      : String(localized: "New audio chunks are deleted after transcription, including failures.")
    return capture + " " + retention + " "
      + String(
        localized:
          "Transcripts, notes and summaries stay until you delete the meeting. Get participants' permission before recording.")
  }

  @ViewBuilder private var engineRows: some View {
    SettingsRow(
      label: String(localized: "Transcription engine"),
      subtitle: MeetingSpeechEngine.current().fallbackMessage
        ?? (usesAPI
          ? String(localized: "Meeting audio is sent to the endpoint below for transcription.")
          : String(localized: "Audio never leaves this Mac."))
    ) {
      Picker("Transcription engine", selection: $provider) {
        ForEach(MeetingSpeechProvider.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.menu)
      .labelsHidden()
      .frame(width: 240)
      .onChange(of: provider) { _, newValue in
        MeetingSpeechPreferences.setProvider(newValue)
        if newValue == .onDevice {
          Task { _ = await MeetingAudioController.requestPermissions() }
        }
      }
    }

    if usesAPI {
      SettingsRow(
        label: String(localized: "Use the AI provider's endpoint"),
        subtitle: String(
          localized:
            "Uses the base URL and API key of the OpenAI-compatible AI provider. Turn off if that gateway doesn't serve /audio/transcriptions."
        )
      ) {
        SettingsToggle(
          isOn: Binding(
            get: { usesLLMEndpoint },
            set: {
              usesLLMEndpoint = $0
              UserDefaults.standard.set($0, forKey: MeetingSpeechPreferences.useLLMEndpointKey)
              MeetingSpeechPreferences.markUnsupported(nil)
            }))
      }

      if !usesLLMEndpoint {
        SettingsRow(label: String(localized: "Transcription base URL")) {
          TextField("https://example.com/v1", text: $sttBaseURL)
            .textFieldStyle(.roundedBorder)
            .frame(width: 260)
            .onSubmit { saveEndpoint() }
        }
        SettingsRow(label: String(localized: "Transcription API key")) {
          HStack(spacing: 6) {
            SecureField(
              sttKeySaved ? String(localized: "Saved in Keychain") : String(localized: "API key"),
              text: $sttKey
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 180)
            SettingsSecondaryButton(title: String(localized: "Save"), action: saveEndpoint)
          }
        }
      }

      SettingsRow(
        label: String(localized: "Transcription model"),
        subtitle: String(localized: "The speech-to-text model name your endpoint expects.")
      ) {
        TextField(MeetingSpeechPreferences.defaultModel, text: $sttModel)
          .textFieldStyle(.roundedBorder)
          .frame(width: 180)
          .onSubmit { saveEndpoint() }
      }
    }
  }

  @ViewBuilder private var summaryRows: some View {
    SettingsRow(
      label: String(localized: "Summarize meetings automatically"),
      subtitle: String(
        localized:
          "When a meeting ends, sends its transcript and your notes to the AI provider set up for Dayflow and adds the summary to the meeting and its timeline cards."
      )
    ) {
      SettingsToggle(
        isOn: Binding(
          get: { autoSummarize },
          set: {
            autoSummarize = $0
            MeetingAudioPreferences.autoSummarize = $0
          }))
    }

    SettingsRow(label: String(localized: "Summary template")) {
      Picker("Summary template", selection: $templateId) {
        Text("Automatic").tag("")
        ForEach(MeetingTemplates.all) { Text(verbatim: $0.title).tag($0.id) }
      }
      .pickerStyle(.menu)
      .labelsHidden()
      .frame(width: 240)
      .onChange(of: templateId) { _, newValue in
        MeetingAudioPreferences.defaultTemplateId = newValue.isEmpty ? nil : newValue
      }
    }

    SettingsRow(
      label: String(localized: "Use meeting transcripts in Chat"),
      subtitle: String(
        localized:
          "When you ask Chat about a meeting, sends the title, time, app, your notes, the summary and the transcript of up to three matching meetings (about 24,000 characters in all) to the AI provider set up for Chat. Never audio. Chat shows which meetings it shared."
      )
    ) {
      SettingsToggle(
        isOn: Binding(
          get: { chatUsesTranscripts },
          set: {
            chatUsesTranscripts = $0
            MeetingAudioPreferences.chatUsesTranscripts = $0
          }))
    }
  }

  private func saveEndpoint() {
    let defaults = UserDefaults.standard
    defaults.set(
      sttBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
      forKey: MeetingSpeechPreferences.baseURLKey)
    defaults.set(
      sttModel.trimmingCharacters(in: .whitespacesAndNewlines),
      forKey: MeetingSpeechPreferences.modelKey)
    let key = sttKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if !key.isEmpty, KeychainManager.shared.store(key, for: MeetingSpeechPreferences.keychainProvider) {
      sttKey = ""
      sttKeySaved = true
    }
    MeetingSpeechPreferences.markUnsupported(nil)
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
