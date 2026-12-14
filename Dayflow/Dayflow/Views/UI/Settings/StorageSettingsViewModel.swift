import AppKit
import Combine
import CoreGraphics
import Foundation

@MainActor
final class StorageSettingsViewModel: ObservableObject {
  @Published var isRefreshingStorage = false
  @Published var storagePermissionGranted: Bool?
  @Published var lastStorageCheck: Date?
  @Published var recordingsUsageBytes: Int64 = 0
  @Published var timelapseUsageBytes: Int64 = 0
  @Published var recordingsLimitBytes: Int64
  @Published var timelapsesLimitBytes: Int64
  @Published var recordingsLimitIndex: Int
  @Published var timelapsesLimitIndex: Int
  @Published var showLimitConfirmation = false
  @Published var pendingLimit: PendingLimit?
  @Published var captureHeight: Int = ScreenshotConfig.captureHeight
  @Published var captureInterval: TimeInterval = ScreenshotConfig.interval
  /// Measured from the last hour of finalized segments; nil until enough has been recorded.
  @Published var observedBytesPerHour: Int64?

  let usageFormatter: ByteCountFormatter = {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useMB, .useGB]
    formatter.countStyle = .file
    return formatter
  }()

  init() {
    let recordingsLimit = StoragePreferences.recordingsLimitBytes
    let timelapseLimit = StoragePreferences.timelapsesLimitBytes

    recordingsLimitBytes = recordingsLimit
    timelapsesLimitBytes = timelapseLimit
    recordingsLimitIndex = Self.indexForLimit(recordingsLimit)
    timelapsesLimitIndex = Self.indexForLimit(timelapseLimit)
  }

  func refreshStorageIfNeeded(isStorageTab: Bool) {
    if storagePermissionGranted == nil && isStorageTab {
      refreshStorageMetrics()
    }
  }

  func runStorageStatusCheck() {
    guard !isRefreshingStorage else { return }
    isRefreshingStorage = true

    let group = DispatchGroup()
    group.enter()
    StorageManager.shared.purgeNow {
      group.leave()
    }
    group.enter()
    TimelapseStorageManager.shared.purgeNow {
      group.leave()
    }
    group.notify(queue: .main) { [weak self] in
      self?.refreshStorageMetrics(force: true)
    }
  }

  func refreshStorageMetrics(force: Bool = false) {
    if !force {
      guard !isRefreshingStorage else { return }
    }
    if !isRefreshingStorage {
      isRefreshingStorage = true
    }

    Task.detached(priority: .utility) { [weak self] in
      let permission = CGPreflightScreenCaptureAccess()
      let recordingsURL = StorageManager.shared.recordingsRoot

      let recordingsSize = StorageSettingsViewModel.directorySize(at: recordingsURL)
      let timelapseSize = TimelapseStorageManager.shared.currentUsageBytes()
      let observedRate = StorageManager.shared.observedRecordingBytesPerHour(
        since: Date().addingTimeInterval(-3600))

      await MainActor.run {
        guard let self else { return }
        self.storagePermissionGranted = permission
        self.recordingsUsageBytes = recordingsSize
        self.timelapseUsageBytes = timelapseSize
        self.observedBytesPerHour = observedRate
        self.lastStorageCheck = Date()
        self.isRefreshingStorage = false

        let recordingsLimit = StoragePreferences.recordingsLimitBytes
        let timelapseLimit = StoragePreferences.timelapsesLimitBytes
        self.recordingsLimitBytes = recordingsLimit
        self.timelapsesLimitBytes = timelapseLimit
        self.recordingsLimitIndex = Self.indexForLimit(recordingsLimit)
        self.timelapsesLimitIndex = Self.indexForLimit(timelapseLimit)
      }
    }
  }

  // MARK: - Recording quality

  func setCaptureHeight(_ height: Int) {
    guard height != captureHeight else { return }
    ScreenshotConfig.captureHeight = height
    captureHeight = height
  }

  func setCaptureInterval(_ interval: TimeInterval) {
    guard interval != captureInterval else { return }
    ScreenshotConfig.interval = interval
    captureInterval = interval
  }

  /// "≈ 10 MB per hour · ≈ 2.5 GB per month at 8 h/day"
  func recordingEstimateText() -> String {
    let perHour = ScreenshotConfig.estimatedBytesPerHour(
      height: captureHeight, interval: captureInterval)
    let perMonth = perHour * 8 * 30
    return
      String(
        localized:
          "≈ \(usageFormatter.string(fromByteCount: perHour)) per hour · ≈ \(usageFormatter.string(fromByteCount: perMonth)) per month at 8 h/day"
      )
  }

  func observedRateText() -> String? {
    guard let observedBytesPerHour else { return nil }
    return
      String(
        localized:
          "Measured over the last hour: \(usageFormatter.string(fromByteCount: observedBytesPerHour)) per hour"
      )
  }

  func storageFooterText() -> String {
    let recordingsText =
      recordingsLimitBytes == Int64.max
      ? String(localized: "Unlimited") : usageFormatter.string(fromByteCount: recordingsLimitBytes)
    let timelapsesText =
      timelapsesLimitBytes == Int64.max
      ? String(localized: "Unlimited") : usageFormatter.string(fromByteCount: timelapsesLimitBytes)
    return
      String(
        localized:
          "Recording cap: \(recordingsText) • Timelapse cap: \(timelapsesText). Lowering a cap immediately deletes the oldest files for that type. Timeline card text stays preserved. Please avoid deleting files manually so you do not remove Dayflow's database."
      )
  }

  func handleLimitSelection(for category: StorageCategory, index: Int) {
    guard Self.storageOptions.indices.contains(index) else { return }
    let newBytes = Self.storageOptions[index].resolvedBytes
    let currentBytes = limitBytes(for: category)
    guard newBytes != currentBytes else { return }

    if newBytes < currentBytes {
      pendingLimit = PendingLimit(category: category, index: index)
      showLimitConfirmation = true
    } else {
      applyLimit(for: category, index: index)
    }
  }

  func applyLimit(for category: StorageCategory, index: Int) {
    guard Self.storageOptions.indices.contains(index) else { return }
    let option = Self.storageOptions[index]
    let newBytes = option.resolvedBytes
    switch category {
    case .recordings:
      StorageManager.shared.updateStorageLimit(bytes: newBytes)
      recordingsLimitBytes = newBytes
      recordingsLimitIndex = index
    case .timelapses:
      TimelapseStorageManager.shared.updateLimit(bytes: newBytes)
      timelapsesLimitBytes = newBytes
      timelapsesLimitIndex = index
    }

    pendingLimit = nil
    showLimitConfirmation = false

    refreshStorageMetrics()
  }

  func openRecordingsFolder() {
    let url = StorageManager.shared.recordingsRoot
    ensureDirectoryExists(url)
    NSWorkspace.shared.open(url)
  }

  func openTimelapseFolder() {
    let url = TimelapseStorageManager.shared.rootURL
    ensureDirectoryExists(url)
    NSWorkspace.shared.open(url)
  }

  private func ensureDirectoryExists(_ url: URL) {
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
      print("⚠️ Failed to ensure directory exists at \(url.path): \(error)")
    }
  }

  private func limitBytes(for category: StorageCategory) -> Int64 {
    switch category {
    case .recordings: return recordingsLimitBytes
    case .timelapses: return timelapsesLimitBytes
    }
  }

  private static func indexForLimit(_ bytes: Int64) -> Int {
    if bytes >= Int64.max {
      return storageOptions.count - 1
    }
    if let exact = storageOptions.firstIndex(where: { $0.resolvedBytes == bytes }) {
      return exact
    }
    for option in storageOptions where option.bytes != nil {
      if bytes <= option.resolvedBytes {
        return option.id
      }
    }
    return storageOptions.count - 1
  }

  nonisolated private static func directorySize(at url: URL) -> Int64 {
    let fileManager = FileManager.default
    guard
      let enumerator = fileManager.enumerator(
        at: url, includingPropertiesForKeys: [.fileAllocatedSizeKey, .totalFileAllocatedSizeKey],
        options: [.skipsHiddenFiles])
    else {
      return 0
    }
    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
      do {
        let values = try fileURL.resourceValues(forKeys: [
          .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
        ])
        total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
      } catch {
        continue
      }
    }
    return total
  }

  static let storageOptions: [StorageLimitOption] = [
    StorageLimitOption(id: 0, label: String(localized: "1 GB"), bytes: 1_000_000_000),
    StorageLimitOption(id: 1, label: String(localized: "2 GB"), bytes: 2_000_000_000),
    StorageLimitOption(id: 2, label: String(localized: "3 GB"), bytes: 3_000_000_000),
    StorageLimitOption(id: 3, label: String(localized: "5 GB"), bytes: 5_000_000_000),
    StorageLimitOption(id: 4, label: String(localized: "10 GB"), bytes: 10_000_000_000),
    StorageLimitOption(id: 5, label: String(localized: "20 GB"), bytes: 20_000_000_000),
    StorageLimitOption(id: 6, label: String(localized: "Unlimited"), bytes: nil),
  ]
}

struct StorageLimitOption: Identifiable {
  let id: Int
  let label: String
  let bytes: Int64?

  var resolvedBytes: Int64 { bytes ?? Int64.max }
  var shortLabel: String {
    guard let bytes else { return "∞" }
    return (bytes / 1_000_000_000).formatted()
  }
}

enum StorageCategory {
  case recordings
  case timelapses

  var displayName: String {
    switch self {
    case .recordings: return String(localized: "Recordings")
    case .timelapses: return String(localized: "Timelapses")
    }
  }
}

struct PendingLimit {
  let category: StorageCategory
  let index: Int
}
