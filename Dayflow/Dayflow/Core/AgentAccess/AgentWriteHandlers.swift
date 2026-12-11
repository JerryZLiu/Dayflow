//
//  AgentWriteHandlers.swift
//  Dayflow
//
//  The write operations the agent bridge accepts, mapped onto the same code
//  paths the UI uses: CategoryStore for categories, StorageManager for cards
//  and goals. A fixed verb list, not arbitrary SQL, on purpose.
//

import Foundation

struct AgentWriteError: Error {
  let code: String
  let message: String
}

@MainActor
enum AgentWriteHandlers {

  struct ActivityUpdateRequest: Equatable {
    let recordId: Int64
    let title: String?
    let category: String?

    var changeDescriptions: [String] {
      var changes: [String] = []
      if title != nil { changes.append("title") }
      if let category { changes.append("category → \(category)") }
      return changes
    }
  }

  enum SummaryField: String, Equatable {
    case summary
    case detailedSummary = "detailed_summary"
  }

  enum SummaryWriteMode: String, Equatable {
    case replace
    case append
  }

  enum ActivityTarget: Equatable {
    case recordId(Int64)
    case at(Date)
  }

  struct ActivitySummaryUpdateRequest: Equatable {
    let target: ActivityTarget
    let field: SummaryField
    let mode: SummaryWriteMode
    let text: String
  }

  /// Caps for agent-written text: one write, and the field after an append.
  static let maxSummaryInputLength = 10_000
  static let maxSummaryFieldLength = 50_000

  static func handle(operation: String, arguments: [String: Any]) throws -> [String: Any] {
    switch operation {
    case "category_add": return try categoryAdd(arguments)
    case "category_update": return try categoryUpdate(arguments)
    case "category_remove": return try categoryRemove(arguments)
    case "activity_update": return try activityUpdate(arguments)
    case "activity_summary_update": return try activitySummaryUpdate(arguments)
    case "activity_delete": return try activityDelete(arguments)
    case "goal_set": return try goalSet(arguments)
    default:
      throw AgentWriteError(code: "unknown_operation", message: "Unknown operation: \(operation)")
    }
  }

  // MARK: - Categories

  private static func resolveCategory(named name: String) throws -> TimelineCategory {
    let matches = CategoryStore.shared.categories.filter {
      $0.name.caseInsensitiveCompare(name) == .orderedSame
    }
    guard let category = matches.first else {
      let names = CategoryStore.shared.categories.map(\.name).joined(separator: ", ")
      throw AgentWriteError(
        code: "not_found", message: "No category named \"\(name)\". Categories: \(names)")
    }
    guard matches.count == 1 else {
      throw AgentWriteError(
        code: "ambiguous", message: "More than one category matches \"\(name)\".")
    }
    return category
  }

  private static func validateHex(_ value: String) throws -> String {
    let hex = value.hasPrefix("#") ? value : "#\(value)"
    let digits = hex.dropFirst()
    guard digits.count == 6, digits.allSatisfy(\.isHexDigit) else {
      throw AgentWriteError(
        code: "invalid_argument", message: "\"\(value)\" is not a hex color like #F96E00.")
    }
    return hex.uppercased()
  }

  private static func categoryAdd(_ arguments: [String: Any]) throws -> [String: Any] {
    guard let name = (arguments["name"] as? String)?.trimmingCharacters(in: .whitespaces),
      !name.isEmpty
    else {
      throw AgentWriteError(code: "invalid_argument", message: "A category name is required.")
    }
    if CategoryStore.shared.categories.contains(where: {
      $0.name.caseInsensitiveCompare(name) == .orderedSame
    }) {
      throw AgentWriteError(
        code: "already_exists", message: "A category named \"\(name)\" already exists.")
    }

    let color = try (arguments["color"] as? String).map(validateHex)
    CategoryStore.shared.addCategory(name: name, colorHex: color)

    if let description = arguments["description"] as? String,
      let created = try? resolveCategory(named: name)
    {
      CategoryStore.shared.updateDetails(description, for: created.id)
    }
    return ["message": "Created \(name)"]
  }

  private static func categoryUpdate(_ arguments: [String: Any]) throws -> [String: Any] {
    guard let name = arguments["name"] as? String else {
      throw AgentWriteError(code: "invalid_argument", message: "A category name is required.")
    }
    let category = try resolveCategory(named: name)
    var changes: [String] = []

    if let newName = (arguments["new_name"] as? String)?.trimmingCharacters(in: .whitespaces),
      !newName.isEmpty, newName != category.name
    {
      CategoryStore.shared.renameCategory(id: category.id, to: newName)
      changes.append("renamed to \(newName)")
    }
    if let colorText = arguments["color"] as? String {
      let color = try validateHex(colorText)
      CategoryStore.shared.assignColor(color, to: category.id)
      changes.append("color \(color)")
    }
    if let description = arguments["description"] as? String {
      CategoryStore.shared.updateDetails(description, for: category.id)
      changes.append("description updated")
    }

    guard !changes.isEmpty else {
      throw AgentWriteError(
        code: "invalid_argument",
        message: "Nothing to change. Pass new_name, color, or description."
      )
    }
    return ["message": "\(category.name): \(changes.joined(separator: ", "))"]
  }

  private static func categoryRemove(_ arguments: [String: Any]) throws -> [String: Any] {
    guard let name = arguments["name"] as? String else {
      throw AgentWriteError(code: "invalid_argument", message: "A category name is required.")
    }
    let category = try resolveCategory(named: name)
    guard !category.isSystem else {
      throw AgentWriteError(
        code: "permission_denied", message: "\"\(category.name)\" is a system category.")
    }

    let affected =
      StorageManager.shared.countTimelineCards(inCategory: category.name)
    CategoryStore.shared.removeCategory(id: category.id)
    return [
      "message":
        "Removed \(category.name). \(affected) past activities keep the label but lose the color.",
      "affected_activities": affected,
    ]
  }

  // MARK: - Activities

  private static func activityUpdate(_ arguments: [String: Any]) throws -> [String: Any] {
    let request = try validatedActivityUpdate(arguments) { name in
      try resolveCategory(named: name).name
    }

    try StorageManager.shared.updateTimelineCard(
      cardId: request.recordId,
      title: request.title,
      category: request.category
    )
    NotificationCenter.default.post(name: .timelineCardUpdatedExternally, object: nil)
    return [
      "message":
        "Updated \(request.recordId): \(request.changeDescriptions.joined(separator: ", "))"
    ]
  }

  static func validatedActivityUpdate(
    _ arguments: [String: Any],
    resolveCategoryName: (String) throws -> String
  ) throws -> ActivityUpdateRequest {
    guard let recordId = arguments["record_id"] as? Int else {
      throw AgentWriteError(code: "invalid_argument", message: "record_id is required.")
    }

    let trimmedTitle =
      (arguments["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = trimmedTitle?.isEmpty == false ? trimmedTitle : nil

    var category: String?
    if let categoryName = arguments["category"] as? String {
      // Resolve every requested value before the database write so a typo can't partially apply.
      category = try resolveCategoryName(categoryName)
    }

    guard title != nil || category != nil else {
      throw AgentWriteError(
        code: "invalid_argument", message: "Nothing to change. Pass title and/or category.")
    }

    return ActivityUpdateRequest(
      recordId: Int64(recordId),
      title: title,
      category: category
    )
  }

  private static func activitySummaryUpdate(_ arguments: [String: Any]) throws -> [String: Any] {
    let request = try validatedActivitySummaryUpdate(arguments)

    let cardId: Int64
    switch request.target {
    case .recordId(let id):
      cardId = id
    case .at(let date):
      let matches = StorageManager.shared.timelineCardIds(containing: date)
      guard let first = matches.first else {
        throw AgentWriteError(
          code: "not_found", message: "No activity covers \(isoString(date)).")
      }
      guard matches.count == 1 else {
        throw AgentWriteError(
          code: "ambiguous",
          message:
            "\(matches.count) activities cover \(isoString(date)): \(matches.map(String.init).joined(separator: ", ")). Pass record_id instead."
        )
      }
      cardId = first
    }

    guard let card = StorageManager.shared.fetchTimelineCard(byId: cardId) else {
      throw AgentWriteError(code: "not_found", message: "No activity with ID \(cardId).")
    }
    let existing = request.field == .summary ? card.summary : card.detailedSummary
    let newValue = try mergedSummaryText(
      existing: existing, text: request.text, mode: request.mode)

    try StorageManager.shared.updateTimelineCardText(
      cardId: cardId, column: request.field.rawValue, value: newValue)
    NotificationCenter.default.post(name: .timelineCardUpdatedExternally, object: nil)

    guard let updated = StorageManager.shared.fetchTimelineCard(byId: cardId) else {
      throw AgentWriteError(code: "not_found", message: "No activity with ID \(cardId).")
    }
    let verb = request.mode == .append ? "Appended to" : "Replaced"
    return [
      "message": "\(verb) \(request.field.rawValue) of \(cardId)",
      "activity": [
        "record_id": updated.id,
        "start": isoString(Date(timeIntervalSince1970: TimeInterval(updated.startTs))),
        "end": isoString(Date(timeIntervalSince1970: TimeInterval(updated.endTs))),
        "title": updated.title,
        "category": updated.category,
        "summary": updated.summary,
        "detailed_summary": updated.detailedSummary,
      ] as [String: Any],
    ]
  }

  static func validatedActivitySummaryUpdate(
    _ arguments: [String: Any]
  ) throws -> ActivitySummaryUpdateRequest {
    let target: ActivityTarget
    switch (arguments["record_id"], arguments["at"]) {
    case (let id as Int, nil):
      target = .recordId(Int64(id))
    case (nil, let at as String):
      guard let date = parseISODate(at.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        throw AgentWriteError(
          code: "invalid_argument",
          message: "at must be an ISO 8601 timestamp like 2026-08-12T14:30:00+02:00.")
      }
      target = .at(date)
    default:
      throw AgentWriteError(
        code: "invalid_argument", message: "Pass exactly one of record_id or at.")
    }

    let field: SummaryField
    if let rawField = arguments["field"] {
      guard let name = rawField as? String, let parsed = SummaryField(rawValue: name) else {
        throw AgentWriteError(
          code: "invalid_argument", message: "field must be summary or detailed_summary.")
      }
      field = parsed
    } else {
      field = .detailedSummary
    }

    let mode: SummaryWriteMode
    if let rawMode = arguments["mode"] {
      guard let name = rawMode as? String, let parsed = SummaryWriteMode(rawValue: name) else {
        throw AgentWriteError(code: "invalid_argument", message: "mode must be replace or append.")
      }
      mode = parsed
    } else {
      mode = .append
    }

    guard
      let text = (arguments["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !text.isEmpty
    else {
      throw AgentWriteError(code: "invalid_argument", message: "text is required.")
    }
    guard text.count <= maxSummaryInputLength else {
      throw AgentWriteError(
        code: "invalid_argument",
        message: "text is \(text.count) characters; the limit is \(maxSummaryInputLength).")
    }

    return ActivitySummaryUpdateRequest(target: target, field: field, mode: mode, text: text)
  }

  /// Append keeps the existing text and adds the new text as its own section.
  static func mergedSummaryText(
    existing: String, text: String, mode: SummaryWriteMode
  ) throws -> String {
    let base = existing.trimmingCharacters(in: .whitespacesAndNewlines)
    let merged: String
    switch mode {
    case .replace: merged = text
    case .append: merged = base.isEmpty ? text : "\(base)\n\n\(text)"
    }
    guard merged.count <= maxSummaryFieldLength else {
      throw AgentWriteError(
        code: "invalid_argument",
        message:
          "The result would be \(merged.count) characters; the limit is \(maxSummaryFieldLength). Use mode replace."
      )
    }
    return merged
  }

  private static func parseISODate(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: text)
  }

  private static func isoString(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = .current
    return formatter.string(from: date)
  }

  private static func activityDelete(_ arguments: [String: Any]) throws -> [String: Any] {
    guard let recordId = arguments["record_id"] as? Int else {
      throw AgentWriteError(code: "invalid_argument", message: "record_id is required.")
    }
    let videoPath = StorageManager.shared.deleteTimelineCard(recordId: Int64(recordId))
    if let videoPath, !videoPath.isEmpty {
      try? FileManager.default.removeItem(atPath: videoPath)
    }
    NotificationCenter.default.post(name: .timelineCardUpdatedExternally, object: nil)
    return ["message": "Deleted activity \(recordId)"]
  }

  // MARK: - Goals

  private static func goalSet(_ arguments: [String: Any]) throws -> [String: Any] {
    guard let focusMinutes = arguments["focus_minutes"] as? Int, focusMinutes > 0 else {
      throw AgentWriteError(
        code: "invalid_argument", message: "A positive focus_minutes value is required.")
    }
    let day = try resolvedGoalDay(arguments)

    let existing = StorageManager.shared.fetchDayGoalPlan(forDay: day)
    let limit =
      arguments["distraction_limit_minutes"] as? Int
      ?? existing?.distractionLimitMinutes ?? 60

    func snapshots(fromNames key: String, fallback: [DayGoalCategorySnapshot]) throws
      -> [DayGoalCategorySnapshot]
    {
      guard let names = arguments[key] as? [String] else { return fallback }
      return try names.enumerated().map { index, name in
        DayGoalCategorySnapshot(category: try resolveCategory(named: name), sortOrder: index)
      }
    }

    let plan = DayGoalPlan(
      day: day,
      focusTargetMinutes: focusMinutes,
      distractionLimitMinutes: limit,
      focusCategories: try snapshots(
        fromNames: "focus_categories", fallback: existing?.focusCategories ?? []),
      distractionCategories: try snapshots(
        fromNames: "distraction_categories", fallback: existing?.distractionCategories ?? []),
      isSkipped: false,
      createdAt: existing?.createdAt ?? 0,
      updatedAt: 0
    )
    StorageManager.shared.saveDayGoalPlan(plan)
    return [
      "message":
        "\(day): \(focusMinutes)m focus target, \(limit)m distraction limit"
    ]
  }

  static func resolvedGoalDay(_ arguments: [String: Any], now: Date = Date()) throws -> String {
    guard let suppliedDate = arguments["date"] else {
      return now.getDayInfoFor4AMBoundary().dayString
    }
    guard let date = suppliedDate as? String else {
      throw AgentWriteError(
        code: "invalid_argument", message: "date must be a YYYY-MM-DD string when provided.")
    }

    let trimmedDate = date.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDate.isEmpty else {
      throw AgentWriteError(
        code: "invalid_argument", message: "date cannot be empty when provided.")
    }
    return trimmedDate
  }
}

extension Notification.Name {
  /// Posted after the agent bridge changes timeline data, so open views refresh.
  static let timelineCardUpdatedExternally = Notification.Name("timelineCardUpdatedExternally")
}
