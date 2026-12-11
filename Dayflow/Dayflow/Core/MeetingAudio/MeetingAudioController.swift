//
//  MeetingAudioController.swift
//  Dayflow
//
//  Starts and stops meeting audio capture. Does nothing unless the user has
//  turned meeting transcription on in Settings. With auto-detect on it
//  checks every few seconds for a call (see `MeetingCallDetector`) while
//  Dayflow is recording; the user can also start and stop it by hand.
//

import AVFoundation
import AppKit
import Combine
import Foundation
import Speech

@MainActor
final class MeetingAudioController: ObservableObject {
  static let shared = MeetingAudioController()

  @Published private(set) var isCapturing = false
  @Published private(set) var isManual = false
  @Published private(set) var currentSource: String?
  @Published private(set) var lastError: String?
  @Published private(set) var processingMeetings: Set<UUID> = []

  private static let pollInterval: TimeInterval = 5

  private var detector = MeetingCallDetector()
  private var recorder: MeetingAudioRecorder?
  private var pollTimer: Timer?
  private var preferencesObserver: NSObjectProtocol?
  private var recordingSub: AnyCancellable?
  private var isTransitioning = false
  /// The meeting being captured; every chunk of one capture shares it.
  private var sessionId: UUID?
  var activeMeetingId: UUID? { sessionId }
  func hasPendingAudio(id: UUID) -> Bool {
    activeMeetingId == id || processingMeetings.contains(id)
  }
  private let pendingChunks = PendingChunkTasks()
  /// Set when the user stops a capture by hand, so auto-detect doesn't start
  /// it again until the microphone has gone quiet.
  private var suppressAutoStart = false

  private init() {}

  /// Called once at launch.
  func start() {
    MeetingAudioRecorder.removeLeftoverAudio()
    do { try MeetingTranscriptStore.shared.cleanupPartialRecordings() }
    catch { lastError = error.localizedDescription }
    preferencesObserver = NotificationCenter.default.addObserver(
      forName: MeetingAudioPreferences.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.applyPreferences() }
    }
    recordingSub = AppState.shared.$isRecording
      .removeDuplicates()
      .sink { [weak self] isRecording in
        guard let self, !isRecording, self.isCapturing, !self.isManual else { return }
        Task { await self.stopCapture() }
      }
    applyPreferences()
  }

  func shutdown() {
    pollTimer?.invalidate()
    pollTimer = nil
    Task { await stopCapture() }
  }

  // MARK: Permissions

  static var microphoneAuthorized: Bool {
    AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
  }

  static var speechAuthorized: Bool {
    SFSpeechRecognizer.authorizationStatus() == .authorized
  }

  /// Asks for the microphone and speech recognition, one prompt each.
  /// Returns true when both are granted.
  static func requestPermissions(needsSpeechRecognition: Bool = true) async -> Bool {
    let mic: Bool
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: mic = true
    case .notDetermined: mic = await AVCaptureDevice.requestAccess(for: .audio)
    default: mic = false
    }
    guard mic else { return false }
    guard needsSpeechRecognition else { return true }

    let speech: SFSpeechRecognizerAuthorizationStatus =
      SFSpeechRecognizer.authorizationStatus() == .notDetermined
      ? await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
      : SFSpeechRecognizer.authorizationStatus()
    return speech == .authorized
  }

  // MARK: Manual control

  func toggleManualCapture() {
    Task {
      if isCapturing {
        suppressAutoStart = MeetingAudioPreferences.autoDetectCalls
        await stopCapture()
      } else {
        await startCapture(source: nil, manual: true)
      }
    }
  }

  // MARK: Detection

  private func applyPreferences() {
    let enabled = MeetingAudioPreferences.isEnabled
    let shouldPoll = enabled && MeetingAudioPreferences.autoDetectCalls
    if shouldPoll, pollTimer == nil {
      let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.poll() }
      }
      RunLoop.main.add(timer, forMode: .common)
      pollTimer = timer
    } else if !shouldPoll {
      pollTimer?.invalidate()
      pollTimer = nil
      detector.reset()
    }
    if !enabled, isCapturing {
      Task { await stopCapture() }
    }
  }

  private func poll() {
    guard !isTransitioning, !isManual, AppState.shared.isRecording else { return }
    let snapshot = currentSnapshot()
    if suppressAutoStart {
      if !snapshot.microphoneInUseByOthers { suppressAutoStart = false }
      return
    }
    switch detector.update(snapshot) {
    case .start(let source):
      Task { await startCapture(source: source, manual: false) }
    case .stop:
      Task { await stopCapture() }
    case .idle, .continueCall:
      break
    }
  }

  private func currentSnapshot() -> MeetingCallSnapshot {
    let front = NSWorkspace.shared.frontmostApplication
    let micInUse: Bool
    if let perProcess = MicrophoneActivityMonitor.isInUseByOtherProcess() {
      micInUse = perProcess
    } else {
      // Before macOS 14.2 our own capture can't be told apart from the call's,
      // so while capturing the call lasts as long as a call app is running.
      let deviceRunning = MicrophoneActivityMonitor.isDefaultInputRunningSomewhere()
      micInUse =
        deviceRunning
        && (!isCapturing
          || NSWorkspace.shared.runningApplications.contains {
            MeetingCallDetector.callApps[$0.bundleIdentifier ?? ""] != nil
              || MeetingCallDetector.browsers.contains($0.bundleIdentifier ?? "")
          })
    }
    return MeetingCallSnapshot(
      frontmostBundleID: front?.bundleIdentifier,
      frontmostWindowTitle: front.flatMap { Self.frontWindowTitle(pid: $0.processIdentifier) },
      microphoneInUseByOthers: micInUse,
      now: Date())
  }

  /// The title of the app's front on-screen window. Needs Screen Recording,
  /// which Dayflow already has.
  private static func frontWindowTitle(pid: pid_t) -> String? {
    guard
      let windows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    return windows.first {
      ($0[kCGWindowOwnerPID as String] as? pid_t) == pid
        && ($0[kCGWindowLayer as String] as? Int) == 0
    }?[kCGWindowName as String] as? String
  }

  // MARK: Capture

  private func startCapture(source: String?, manual: Bool) async {
    guard MeetingAudioPreferences.isEnabled, !isCapturing, !isTransitioning else { return }
    let usesOnDevice: Bool
    if case .onDevice = MeetingSpeechEngine.current() { usesOnDevice = true } else { usesOnDevice = false }
    guard Self.microphoneAuthorized, !usesOnDevice || Self.speechAuthorized else {
      lastError = String(localized: "Meeting transcription needs Microphone and Speech Recognition access.")
      detector.reset()
      return
    }
    guard !usesOnDevice || MeetingTranscriber.isOnDeviceRecognitionAvailable else {
      lastError = MeetingTranscriberError.onDeviceRecognitionUnavailable.errorDescription
      detector.reset()
      return
    }

    isTransitioning = true
    defer { isTransitioning = false }
    let recorder = MeetingAudioRecorder()
    let sessionId = UUID()
    let pendingChunks = self.pendingChunks
    recorder.onChunk = { [weak self] chunk in
      guard let self else { return }
      pendingChunks.add(
        Task.detached(priority: .utility) {
          do {
            try await MeetingTranscriber.shared.process(
              chunk, source: source, sessionId: sessionId)
          } catch {
            await MainActor.run { self.lastError = error.localizedDescription }
          }
        })
    }
    recorder.onUnexpectedStop = { [weak self] in
      Task { @MainActor in self?.didStop() }
    }
    do {
      try await recorder.start()
      self.recorder = recorder
      self.sessionId = sessionId
      isCapturing = true
      isManual = manual
      currentSource = source
      lastError = nil
      AnalyticsService.shared.capture(
        "meeting_capture_started", ["trigger": manual ? "manual" : "auto"])
    } catch {
      lastError = error.localizedDescription
      detector.reset()
    }
  }

  private func stopCapture() async {
    guard let recorder, !isTransitioning else { return }
    isTransitioning = true
    defer { isTransitioning = false }
    await recorder.stop()
    didStop()
    AnalyticsService.shared.capture("meeting_capture_stopped")
  }

  private func didStop() {
    if let sessionId {
      processingMeetings.insert(sessionId)
      // Summarize once the last chunk has been transcribed.
      let tasks = pendingChunks.drain()
      Task { @MainActor in
        for task in tasks { await task.value }
        processingMeetings.remove(sessionId)
        MeetingInsights.shared.meetingDidEnd(id: sessionId)
      }
    }
    sessionId = nil
    recorder = nil
    isCapturing = false
    isManual = false
    currentSource = nil
    detector.reset()
  }
}

/// Transcription tasks for the current capture's chunks.
private final class PendingChunkTasks: @unchecked Sendable {
  private let lock = NSLock()
  private var tasks: [Task<Void, Never>] = []

  func add(_ task: Task<Void, Never>) {
    lock.lock()
    tasks.append(task)
    lock.unlock()
  }

  func drain() -> [Task<Void, Never>] {
    lock.lock()
    defer { lock.unlock() }
    let drained = tasks
    tasks.removeAll()
    return drained
  }
}
