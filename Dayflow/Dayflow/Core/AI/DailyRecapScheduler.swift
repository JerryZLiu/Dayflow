//
//  DailyRecapScheduler.swift
//  Dayflow
//

import Foundation

final class DailyRecapScheduler: @unchecked Sendable {
  static let shared = DailyRecapScheduler()

  private let queue = DispatchQueue(label: "com.dayflow.dailyRecapScheduler", qos: .utility)
  private var timer: DispatchSourceTimer?
  private var isRunningCheck = false
  private let attemptBudget = DailyRecapAttemptBudget()

  private let checkInterval: TimeInterval = 5 * 60
  private let sourceLookbackWindowDays = 3

  private init() {}

  func start() {
    queue.async { [weak self] in
      self?.startOnQueue()
    }
  }

  func stop() {
    queue.async { [weak self] in
      self?.stopOnQueue()
    }
  }

  private func startOnQueue() {
    stopOnQueue()

    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + checkInterval, repeating: checkInterval)
    timer.setEventHandler { [weak self] in
      self?.triggerCheckOnQueue()
      // The Daily brief rides the same 5-minute tick, so a Mac left open
      // overnight still builds the brief once the new day starts at 4am.
      Task { @MainActor in
        DailyBriefStore.shared.runIfNeeded(trigger: "timer")
      }
    }
    timer.resume()
    self.timer = timer

    triggerCheckOnQueue()
  }

  private func stopOnQueue() {
    timer?.setEventHandler {}
    timer?.cancel()
    timer = nil
    // An in-flight check still owns this flag until its defer runs.
  }

  private func triggerCheckOnQueue() {
    guard !isRunningCheck else {
      return
    }

    isRunningCheck = true
    Task.detached(priority: .utility) { [weak self] in
      await self?.runCheck()
    }
  }

  private func runCheck() async {
    defer {
      queue.async { [weak self] in
        self?.isRunningCheck = false
      }
    }

    guard UserDefaults.standard.bool(forKey: "isDailyUnlocked") else {
      return
    }

    let now = Date()
    let hour = Calendar.current.component(.hour, from: now)

    guard hour >= 4 else {
      return
    }

    let currentDay = now.getDayInfoFor4AMBoundary()
    let targetDay = currentDay.dayString

    guard StorageManager.shared.fetchDailyStandup(forDay: targetDay) == nil else {
      return
    }

    let minimumActivityMinutes = 180
    guard
      let sourceDay = recapSourceDay(
        before: currentDay.startOfDay,
        targetDayString: targetDay,
        minimumActivityMinutes: minimumActivityMinutes
      )
    else {
      return
    }

    let sourceDayString = sourceDay.dayString
    let selectedProvider = DailyRecapGenerator.shared.selectedProvider()
    let providerAvailability =
      DailyRecapGenerator.shared.availabilitySnapshot()[selectedProvider]
      ?? DailyRecapProviderAvailability(
        isAvailable: true,
        detail: selectedProvider.pickerSubtitle
      )
    guard selectedProvider.canGenerate else {
      return
    }

    guard providerAvailability.isAvailable else {
      return
    }

    // Reserve before generation so failures and app restarts cannot restart the retry loop.
    guard attemptBudget.reserveAttempt(forDay: targetDay) != nil else {
      return
    }

    let cards = StorageManager.shared.fetchTimelineCards(forDay: sourceDayString)

    do {
      let context = DailyRecapGenerationContext(
        targetDayString: targetDay,
        sourceDayString: sourceDayString,
        cards: cards,
        highlightsTitle: "Yesterday's highlights",
        tasksTitle: "Today's tasks",
        blockersTitle: "Blockers"
      )
      let draft = try await DailyRecapGenerator.shared.generate(context: context)
      guard let payloadJSON = draft.encodedJSONString() else {
        return
      }

      StorageManager.shared.saveDailyStandup(forDay: targetDay, payloadJSON: payloadJSON)
      guard StorageManager.shared.fetchDailyStandup(forDay: targetDay) != nil else {
        return
      }

      await MainActor.run {
        NotificationService.shared.scheduleDailyRecapReadyNotification(forDay: targetDay)
      }
    } catch {
    }
  }

  private func recapSourceDay(
    before targetStart: Date,
    targetDayString: String,
    minimumActivityMinutes: Int
  ) -> (dayString: String, startOfDay: Date, endOfDay: Date)? {
    let consumedSourceDays = DailyRecapSourceDayResolver.consumedSourceDays(
      from: StorageManager.shared.fetchAllDailyStandups(excludingDay: targetDayString)
    )
    guard
      let candidate = DailyRecapSourceDayResolver.sourceDay(
        before: targetStart,
        lookbackWindowDays: sourceLookbackWindowDays,
        consumedSourceDays: consumedSourceDays,
        hasMinimumActivity: { dayString in
          StorageManager.shared.hasMinimumTimelineActivity(
            forDay: dayString,
            minimumMinutes: minimumActivityMinutes
          )
        })
    else {
      return nil
    }

    return (
      dayString: candidate.dayString,
      startOfDay: candidate.startOfDay,
      endOfDay: candidate.endOfDay
    )
  }
}
