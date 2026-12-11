//
//  MeetingAudioRecorder.swift
//  Dayflow
//
//  Records a call's audio in short chunks for on-device transcription.
//  System audio (everyone else on the call) comes from ScreenCaptureKit,
//  which Dayflow already has permission for. The microphone (the user) comes
//  from ScreenCaptureKit on macOS 15 and from AVAudioEngine before that.
//
//  Audio is written as compressed files to a temporary folder and handed to
//  the transcriber every `chunkDuration`; finalized chunks are retained with
//  their meeting unless the user disables recording retention.
//

import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

struct MeetingAudioChunk: Sendable {
  struct Track: Sendable {
    let speaker: MeetingSpeaker
    let url: URL
    /// When the first sample in the file was captured.
    let startedAt: Date
  }

  let startedAt: Date
  let endedAt: Date
  let tracks: [Track]
}

final class MeetingAudioRecorder: NSObject, @unchecked Sendable {
  static let chunkDuration: TimeInterval = 5 * 60

  static var temporaryRoot: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "DayflowMeetingAudio", isDirectory: true)
  }

  /// Removes unfinished temporary chunks left behind by a crash or force quit.
  /// Retained recordings under Application Support are never touched here.
  static func removeLeftoverAudio() {
    try? FileManager.default.removeItem(at: temporaryRoot)
  }

  /// Called on the recorder's queue with every finished chunk.
  var onChunk: (@Sendable (MeetingAudioChunk) -> Void)?
  /// Called when ScreenCaptureKit ends the stream on its own.
  var onUnexpectedStop: (@Sendable () -> Void)?

  /// Everything below is only touched on `queue`.
  private let queue = DispatchQueue(label: "com.dayflow.meetings.audio", qos: .userInitiated)
  private var stream: SCStream?
  private var engine: AVAudioEngine?
  private var chunkStartedAt: Date?
  private var writers: [MeetingSpeaker: (file: AVAudioFile, url: URL, startedAt: Date)] = [:]

  func start() async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard let display = content.displays.first else {
      throw NSError(
        domain: "MeetingAudioRecorder", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "No display to attach audio capture to."])
    }

    let filter = SCContentFilter(display: display, excludingWindows: [])
    let config = SCStreamConfiguration()
    config.capturesAudio = true
    config.excludesCurrentProcessAudio = true
    config.sampleRate = 48_000
    config.channelCount = 1
    // Audio is all we want; keep the video side as cheap as it can be.
    config.width = 2
    config.height = 2
    config.minimumFrameInterval = CMTime(value: 10, timescale: 1)
    config.queueDepth = 3
    var micFromStream = false
    if #available(macOS 15.0, *) {
      config.captureMicrophone = true
      micFromStream = true
    }

    let stream = SCStream(filter: filter, configuration: config, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    if #available(macOS 15.0, *) {
      try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
    }
    try await stream.startCapture()
    queue.sync {
      self.stream = stream
      self.chunkStartedAt = Date()
    }

    if !micFromStream {
      try startEngineMicrophone()
    }
  }

  /// Stops capture and hands over the last, partial chunk.
  func stop() async {
    let (stream, engine) = queue.sync { (self.stream, self.engine) }
    engine?.inputNode.removeTap(onBus: 0)
    engine?.stop()
    try? await stream?.stopCapture()
    queue.sync {
      self.stream = nil
      self.engine = nil
      self.finishChunk(at: Date())
      self.chunkStartedAt = nil
    }
  }

  private func startEngineMicrophone() throws {
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
      guard let self else { return }
      self.queue.sync { self.write(buffer, speaker: .me) }
    }
    try engine.start()
    queue.sync { self.engine = engine }
  }

  // MARK: Writing (on `queue`)

  private func write(_ buffer: AVAudioPCMBuffer, speaker: MeetingSpeaker) {
    guard let chunkStartedAt, buffer.frameLength > 0 else { return }
    let now = Date()
    if now.timeIntervalSince(chunkStartedAt) >= Self.chunkDuration {
      finishChunk(at: now)
      self.chunkStartedAt = now
    }

    if writers[speaker] == nil {
      do {
        try FileManager.default.createDirectory(
          at: Self.temporaryRoot, withIntermediateDirectories: true)
        let url = Self.temporaryRoot.appendingPathComponent(
          "\(speaker.rawValue)-\(UUID().uuidString).m4a")
        let format = buffer.format
        let settings: [String: Any] = [
          AVFormatIDKey: kAudioFormatMPEG4AAC,
          AVSampleRateKey: format.sampleRate,
          AVNumberOfChannelsKey: format.channelCount,
        ]
        let file = try AVAudioFile(
          forWriting: url, settings: settings, commonFormat: format.commonFormat,
          interleaved: format.isInterleaved)
        writers[speaker] = (file, url, now)
      } catch {
        print("⚠️ [MeetingAudioRecorder] Could not open audio file: \(error)")
        return
      }
    }

    do {
      try writers[speaker]?.file.write(from: buffer)
    } catch {
      print("⚠️ [MeetingAudioRecorder] Could not write audio: \(error)")
    }
  }

  private func finishChunk(at end: Date) {
    guard let chunkStartedAt else { return }
    let tracks = writers.map { speaker, writer in
      MeetingAudioChunk.Track(speaker: speaker, url: writer.url, startedAt: writer.startedAt)
    }
    // Releasing the files finishes them.
    writers.removeAll()
    guard !tracks.isEmpty else { return }
    onChunk?(MeetingAudioChunk(startedAt: chunkStartedAt, endedAt: end, tracks: tracks))
  }

  static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
    guard sampleBuffer.isValid, let description = sampleBuffer.formatDescription else {
      return nil
    }
    let format = AVAudioFormat(cmAudioFormatDescription: description)
    let frames = AVAudioFrameCount(sampleBuffer.numSamples)
    guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
    else { return nil }
    buffer.frameLength = frames
    let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
    return status == noErr ? buffer : nil
  }
}

extension MeetingAudioRecorder: SCStreamOutput, SCStreamDelegate {
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    let speaker: MeetingSpeaker
    switch type {
    case .audio:
      speaker = .others
    case .screen:
      return
    default:
      if #available(macOS 15.0, *), type == .microphone {
        speaker = .me
      } else {
        return
      }
    }
    guard let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
    write(buffer, speaker: speaker)
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    print("⚠️ [MeetingAudioRecorder] Audio capture stopped: \(error.localizedDescription)")
    queue.async {
      self.engine?.inputNode.removeTap(onBus: 0)
      self.engine?.stop()
      self.engine = nil
      self.stream = nil
      self.finishChunk(at: Date())
      self.chunkStartedAt = nil
      self.onUnexpectedStop?()
    }
  }
}
