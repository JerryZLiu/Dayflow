//
//  MicrophoneActivityMonitor.swift
//  Dayflow
//
//  Whether some other app is recording from the microphone, read from Core
//  Audio without opening the microphone ourselves.
//

import CoreAudio
import Foundation

enum MicrophoneActivityMonitor {
  /// True when a process other than Dayflow is taking microphone input. Nil
  /// when this macOS can't tell processes apart (before 14.2); callers then
  /// fall back to `isDefaultInputRunningSomewhere`.
  static func isInUseByOtherProcess() -> Bool? {
    guard #available(macOS 14.2, *) else { return nil }
    let ownPID = ProcessInfo.processInfo.processIdentifier
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
    else { return nil }
    var processes = [AudioObjectID](
      repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes) == noErr
    else { return nil }

    for process in processes {
      guard let pid: pid_t = read(kAudioProcessPropertyPID, of: process), pid != ownPID else {
        continue
      }
      if let running: UInt32 = read(kAudioProcessPropertyIsRunningInput, of: process),
        running != 0
      {
        return true
      }
    }
    return false
  }

  /// True when anything, Dayflow included, is using the default input device.
  static func isDefaultInputRunningSomewhere() -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
      device != kAudioObjectUnknown
    else { return false }
    let running: UInt32? = read(kAudioDevicePropertyDeviceIsRunningSomewhere, of: device)
    return (running ?? 0) != 0
  }

  private static func read<T>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID)
    -> T?
  {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { pointer.deallocate() }
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else {
      return nil
    }
    return pointer.pointee
  }
}
