//
//  AntigravityPreferences.swift
//  Dayflow
//

import Foundation

struct AntigravityModelOption: Codable, Equatable, Hashable, Identifiable, Sendable {
  let id: String
  let displayName: String

  static let defaultModel = AntigravityModelOption(
    id: "gemini-4-hydrogen-low",
    displayName: "Gemini 4 Hydrogen (Low)"
  )
}

enum AntigravityModelCatalog {
  private static let cacheKey = "antigravityAvailableModelsCache_v1"

  /// Verified fallback catalog (ordered with lightweight Hydrogen models first).
  static let fallbackModels: [AntigravityModelOption] = [
    AntigravityModelOption(id: "gemini-4-hydrogen-low", displayName: "Gemini 4 Hydrogen (Low)"),
    AntigravityModelOption(
      id: "gemini-4-hydrogen-medium", displayName: "Gemini 4 Hydrogen (Medium)"),
    AntigravityModelOption(id: "gemini-4-hydrogen-high", displayName: "Gemini 4 Hydrogen (High)"),
    AntigravityModelOption(
      id: "gemini-4-hydrogen-xhigh", displayName: "Gemini 4 Hydrogen (XHigh)"),
    AntigravityModelOption(id: "gemini-helium-low", displayName: "Gemini Helium (Low)"),
    AntigravityModelOption(id: "gemini-helium-medium", displayName: "Gemini Helium (Medium)"),
    AntigravityModelOption(id: "gemini-helium-high", displayName: "Gemini Helium (High)"),
    AntigravityModelOption(id: "gemini-helium-xhigh", displayName: "Gemini Helium (XHigh)"),
    AntigravityModelOption(id: "gemini-4-carbon-low", displayName: "Gemini 4 Carbon (Low)"),
    AntigravityModelOption(id: "gemini-4-carbon-medium", displayName: "Gemini 4 Carbon (Medium)"),
    AntigravityModelOption(id: "gemini-4-carbon-high", displayName: "Gemini 4 Carbon (High)"),
    AntigravityModelOption(id: "gemini-4-neon-low", displayName: "Gemini 4 Neon (Low)"),
    AntigravityModelOption(id: "gemini-4-neon-medium", displayName: "Gemini 4 Neon (Medium)"),
    AntigravityModelOption(id: "gemini-4-neon-high", displayName: "Gemini 4 Neon (High)"),
    AntigravityModelOption(id: "gemini-4-neon-xhigh", displayName: "Gemini 4 Neon (XHigh)"),
    AntigravityModelOption(id: "claude-sonnet-5-5-low", displayName: "Claude Sonnet 5.5 (Low)"),
    AntigravityModelOption(
      id: "claude-sonnet-5-5-medium", displayName: "Claude Sonnet 5.5 (Medium)"),
    AntigravityModelOption(id: "claude-sonnet-5-5-high", displayName: "Claude Sonnet 5.5 (High)"),
    AntigravityModelOption(id: "claude-opus-5-5-low", displayName: "Claude Opus 5.5 (Low)"),
    AntigravityModelOption(id: "claude-opus-5-5-medium", displayName: "Claude Opus 5.5 (Medium)"),
    AntigravityModelOption(id: "claude-opus-5-5-high", displayName: "Claude Opus 5.5 (High)"),
  ]

  /// Parses `agy models` stdout (`<model-id>\t<Display Name>` or `<model-id>   <Display Name>`).
  static func parseCLIOutput(_ stdout: String) -> [AntigravityModelOption] {
    var seen = Set<String>()
    var parsed: [AntigravityModelOption] = []

    for rawLine in stdout.components(separatedBy: .newlines) {
      // Strip any carriage-return spinner fragments before the actual line content.
      let afterCR = rawLine.components(separatedBy: "\r").last ?? rawLine
      let trimmed = afterCR.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      guard !trimmed.hasPrefix("Fetching "), !trimmed.hasPrefix("Error") else { continue }

      let id: String
      let name: String
      if let tabIndex = trimmed.firstIndex(of: "\t") {
        id = String(trimmed[..<tabIndex]).trimmingCharacters(in: .whitespaces)
        name = String(trimmed[trimmed.index(after: tabIndex)...])
          .trimmingCharacters(in: .whitespaces)
      } else if let splitRange = trimmed.range(of: #"\s{2,}"#, options: .regularExpression) {
        id = String(trimmed[..<splitRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        name = String(trimmed[splitRange.upperBound...]).trimmingCharacters(in: .whitespaces)
      } else {
        continue
      }

      guard !id.isEmpty, !id.contains(" "), seen.insert(id).inserted else { continue }
      parsed.append(AntigravityModelOption(id: id, displayName: name.isEmpty ? id : name))
    }

    return parsed
  }

  /// Queries the local `agy` CLI for the user's live available models and caches them.
  static func fetchAvailableModels(
    defaults: UserDefaults = .standard
  ) -> [AntigravityModelOption]? {
    let result = LoginShellRunner.run("agy models", timeout: 15)
    guard result.exitCode == 0 else { return nil }
    let models = parseCLIOutput(result.stdout)
    guard !models.isEmpty else { return nil }
    saveCache(models, to: defaults)
    return models
  }

  static func saveCache(
    _ models: [AntigravityModelOption],
    to defaults: UserDefaults = .standard
  ) {
    guard !models.isEmpty, let data = try? JSONEncoder().encode(models) else { return }
    defaults.set(data, forKey: cacheKey)
  }

  static func loadCachedOrFallback(
    from defaults: UserDefaults = .standard
  ) -> [AntigravityModelOption] {
    if let data = defaults.data(forKey: cacheKey),
      let cached = try? JSONDecoder().decode([AntigravityModelOption].self, from: data),
      !cached.isEmpty
    {
      return cached
    }
    return fallbackModels
  }

  static func displayName(
    for modelId: String,
    in catalog: [AntigravityModelOption]? = nil
  ) -> String {
    let list = catalog ?? loadCachedOrFallback()
    if let match = list.first(where: { $0.id == modelId }) {
      return match.displayName
    }
    if let fallback = fallbackModels.first(where: { $0.id == modelId }) {
      return fallback.displayName
    }
    return modelId
  }
}

struct AntigravityModelPreference: Codable, Equatable, Sendable {
  private static let storageKey = "antigravitySelectedModel_v2"
  private static let legacyStorageKey = "antigravitySelectedModel_v1"

  let modelId: String

  static let `default` = AntigravityModelPreference(
    modelId: AntigravityModelOption.defaultModel.id
  )

  var displayName: String {
    AntigravityModelCatalog.displayName(for: modelId)
  }

  static func load(from defaults: UserDefaults = .standard) -> AntigravityModelPreference {
    if let data = defaults.data(forKey: storageKey),
      let preference = try? JSONDecoder().decode(AntigravityModelPreference.self, from: data),
      !preference.modelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return preference
    }
    // Migrate v1 {"primary":"gemini-4-hydrogen-low"} if present.
    if let legacyData = defaults.data(forKey: legacyStorageKey),
      let dict = try? JSONSerialization.jsonObject(with: legacyData) as? [String: Any],
      let primary = dict["primary"] as? String,
      !primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      let migrated = AntigravityModelPreference(modelId: primary)
      migrated.save(to: defaults)
      return migrated
    }
    return .default
  }

  func save(to defaults: UserDefaults = .standard) {
    if let data = try? JSONEncoder().encode(self) {
      defaults.set(data, forKey: Self.storageKey)
    }
  }
}

enum AntigravityPromptPreferences {
  private static let overridesKey = "antigravityPromptOverrides"

  static func load(from defaults: UserDefaults = .standard) -> ActivityCardPromptOverrides {
    guard let data = defaults.data(forKey: overridesKey) else {
      return ActivityCardPromptOverrides()
    }
    guard let decoded = try? JSONDecoder().decode(ActivityCardPromptOverrides.self, from: data)
    else {
      return ActivityCardPromptOverrides()
    }
    return decoded
  }

  static func save(_ overrides: ActivityCardPromptOverrides, to defaults: UserDefaults = .standard)
  {
    if overrides.isEmpty {
      defaults.removeObject(forKey: overridesKey)
      return
    }
    if let data = try? JSONEncoder().encode(overrides) {
      defaults.set(data, forKey: overridesKey)
    }
  }

  static func reset(in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: overridesKey)
  }
}
