import Foundation
import OSLog
import ServiceManagement

@MainActor
final class LaunchAtLoginManager: ObservableObject {
  static let shared = LaunchAtLoginManager()

  @Published private(set) var isEnabled: Bool = false

  /// Set once launch at login has been turned on by default for this install, so we never
  /// turn it back on after someone switches it off.
  private static let defaultAppliedKey = "launchAtLoginDefaultApplied"

  private let logger = Logger(subsystem: "com.dayflow.app", category: "launch_at_login")

  private init() {
    // Don't block init - refresh asynchronously
    Task {
      await refreshStatusAsync()
    }
  }

  /// Ensure the cached state is warmed up at launch so UI reflects the system toggle.
  func bootstrapDefaultPreference() {
    refreshStatusInBackground()
  }

  /// Re-reads the status without blocking. SMAppService.mainApp.status makes a synchronous
  /// XPC call that can take 5+ seconds.
  func refreshStatusInBackground() {
    Task {
      await refreshStatusAsync()
    }
  }

  /// Re-sync with System Settings, e.g. if the user adds/removes Dayflow manually.
  /// This is the synchronous version for use in setEnabled() after user action.
  func refreshStatus() {
    apply(status: SMAppService.mainApp.status)
  }

  /// Async version that runs the XPC call off the main actor to avoid blocking
  private func refreshStatusAsync() async {
    // Run XPC call on background thread
    let status = await Task.detached(priority: .utility) {
      SMAppService.mainApp.status
    }.value
    apply(status: status)
  }

  private func apply(status: SMAppService.Status) {
    let enabled = (status == .enabled)
    if isEnabled != enabled {
      logger.debug(
        "Launch at login status changed → \(enabled ? "enabled" : "disabled") [status=\(String(describing: status))]"
      )
    }
    isEnabled = enabled
  }

  /// Register or unregister the main app as a login item from the Settings toggle.
  func setEnabled(_ enabled: Bool) {
    guard enabled != isEnabled else { return }

    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      isEnabled = enabled
      logger.info("Launch at login \(enabled ? "enabled" : "disabled") successfully")
    } catch {
      logger.error(
        "Failed to \(enabled ? "enable" : "disable") launch at login: \(error.localizedDescription, privacy: .public)"
      )
    }
    refreshStatusInBackground()
  }

  /// Turns launch at login on once per install, without asking. `source` is
  /// "onboarding" for new users and "existing_user" for people who onboarded before this
  /// shipped. If someone already switched Dayflow off in System Settings (requires_approval),
  /// we leave it off.
  func enableByDefaultIfNeeded(source: String) {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: Self.defaultAppliedKey) else { return }
    defaults.set(true, forKey: Self.defaultAppliedKey)

    Task {
      let result = await Task.detached(priority: .utility) { () -> String in
        switch SMAppService.mainApp.status {
        case .enabled:
          return "already_enabled"
        case .requiresApproval:
          return "skipped_user_disabled"
        default:
          do {
            try SMAppService.mainApp.register()
            return "registered"
          } catch {
            return "failed"
          }
        }
      }.value

      await refreshStatusAsync()

      logger.info("Launch at login default applied: \(result, privacy: .public)")
    }
  }
}
