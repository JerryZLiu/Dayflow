import Foundation

enum DailyRecapProvider: String, Codable, CaseIterable, Sendable {
  case dayflow
  case local
  case gemini
  case chatgpt
  case claude
  case copilot
  case custom
  case none

  private static let storageKey = "dailyRecapProvider_v1"
  static let allCases: [DailyRecapProvider] = [
    .dayflow,
    .claude,
    .chatgpt,
    .gemini,
    .local,
    .copilot,
    .custom,
    .none,
  ]

  static func load(from defaults: UserDefaults = .standard) -> DailyRecapProvider {
    if let rawValue = defaults.string(forKey: storageKey),
      let provider = DailyRecapProvider(rawValue: rawValue)
    {
      return provider
    }

    let provider = migrateInitialSelection(from: defaults)
    provider.save(to: defaults)
    return provider
  }

  func save(to defaults: UserDefaults = .standard) {
    defaults.set(rawValue, forKey: Self.storageKey)
  }

  private static func migrateInitialSelection(from defaults: UserDefaults) -> DailyRecapProvider {
    if defaults.bool(forKey: "isDailyUnlocked") {
      return .dayflow
    }

    guard let providerID = (try? LLMProviderRoutingStore.load(from: defaults))?.primary else {
      return .none
    }

    switch providerID {
    case .gemini:
      return .gemini
    case .dayflow:
      return .dayflow
    case .chatGPT:
      return .chatgpt
    case .claude:
      return .claude
    case .local:
      return .local
    case .openAICompatible, .copilot:
      return .none
    }
  }

  var analyticsName: String {
    rawValue
  }

  var displayName: String {
    switch self {
    case .dayflow:
      return String(localized: "Dayflow backend")
    case .local:
      return String(localized: "Local")
    case .gemini:
      return String(localized: "Gemini")
    case .chatgpt:
      return String(localized: "ChatGPT")
    case .claude:
      return String(localized: "Claude")
    case .copilot:
      return String(localized: "GitHub Copilot")
    case .custom:
      return String(localized: "Custom endpoint")
    case .none:
      return String(localized: "No provider")
    }
  }

  var selectionLabel: String {
    switch self {
    case .dayflow:
      return String(localized: "Dayflow backend")
    case .local:
      return String(localized: "Local")
    case .gemini:
      return GeminiModelPreference.default.primary.displayName
    case .chatgpt:
      return String(localized: "GPT-6 Astra")
    case .claude:
      return String(localized: "Claude Opus")
    case .copilot, .custom:
      return modelOrTool.map { "\(displayName) · \($0)" } ?? displayName
    case .none:
      return String(localized: "No provider selected (Daily off)")
    }
  }

  var pickerSubtitle: String {
    switch self {
    case .dayflow:
      return String(localized: "Uses Dayflow's hosted service for best performance.")
    case .local:
      return String(
        localized: "Uses Ollama, LM Studio, or another local-compatible server on this Mac.")
    case .gemini:
      return GeminiModelPreference.default.primary.displayName
    case .chatgpt:
      return String(localized: "GPT-6 Astra")
    case .claude:
      return String(localized: "Claude Opus")
    case .copilot:
      return modelOrTool ?? String(localized: "Uses the GitHub Copilot CLI default model.")
    case .custom:
      return modelOrTool ?? String(localized: "Uses the OpenAI-compatible provider in Settings.")
    case .none:
      return String(localized: "Turns off Daily recap generation until you pick another provider.")
    }
  }

  var runtimeLabel: String {
    switch self {
    case .dayflow:
      return "dayflow_backend"
    case .local:
      return "local_llm"
    case .gemini:
      return "gemini_direct"
    case .chatgpt, .claude:
      return "chat_cli"
    case .copilot:
      return LLMProviderID.copilot.rawValue
    case .custom:
      return LLMProviderID.openAICompatible.rawValue
    case .none:
      return "disabled"
    }
  }

  var modelOrTool: String? {
    switch self {
    case .dayflow:
      return nil
    case .local:
      return Self.currentLocalModelID()
    case .gemini:
      return GeminiModelPreference.default.primary.rawValue
    case .chatgpt:
      return "gpt-6-astra"
    case .claude:
      return "opus"
    case .copilot:
      let model = CopilotPreferences.modelID()
      return model.isEmpty ? nil : model
    case .custom:
      return OpenAICompatiblePreferences.load()?.modelID
    case .none:
      return nil
    }
  }

  var canGenerate: Bool {
    self != .none
  }

  var usesDayflowInputs: Bool {
    self == .dayflow
  }

  private static func currentLocalModelID(from defaults: UserDefaults = .standard) -> String? {
    let trimmed = defaults.string(forKey: "llmLocalModelId")?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if let trimmed, !trimmed.isEmpty {
      return trimmed
    }

    let rawEngine = defaults.string(forKey: "llmLocalEngine") ?? LocalEngine.ollama.rawValue
    let engine = LocalEngine(rawValue: rawEngine) ?? .ollama
    return LocalModelPreferences.defaultModelId(for: engine)
  }
}

enum DailyStandupPlaceholder {
  static let notGeneratedMessage =
    "Daily data has not been generated yet. If this is unexpected, please report a bug."
  static let todayNotGeneratedMessage = "Today's daily recap will be generated tomorrow morning."
  static let insufficientHistoryMessage =
    "Not enough captured activity in the previous 3 days to generate a standup."
  static let noProviderSelectedMessage =
    "No Daily provider is selected. Click the gear button above, then choose a provider to turn recap generation back on."
}

struct DailyStandupGenerationMetadata: Codable, Equatable, Sendable {
  var provider: DailyRecapProvider
  var runtime: String
  var modelOrTool: String?
  var sourceDay: String?
  var generatedAt: Date?

  init(
    provider: DailyRecapProvider,
    runtime: String? = nil,
    modelOrTool: String? = nil,
    sourceDay: String? = nil,
    generatedAt: Date? = Date()
  ) {
    self.provider = provider
    self.runtime = runtime ?? provider.runtimeLabel
    self.modelOrTool = modelOrTool ?? provider.modelOrTool
    self.sourceDay = sourceDay
    self.generatedAt = generatedAt
  }

  static let legacyDayflow = DailyStandupGenerationMetadata(
    provider: .dayflow,
    generatedAt: nil
  )

  var displayLabel: String {
    switch provider {
    case .dayflow:
      return String(localized: "Dayflow backend")
    case .local:
      return modelOrTool ?? String(localized: "Local")
    case .gemini:
      return modelOrTool.flatMap(GeminiModel.init(rawValue:))?.displayName
        ?? modelOrTool ?? String(localized: "Gemini")
    case .chatgpt:
      return modelOrTool == "gpt-5.6-sol"
        ? String(localized: "GPT-5.6 Sol") : String(localized: "GPT-6 Astra")
    case .claude:
      return String(localized: "Claude Opus")
    case .copilot, .custom:
      return modelOrTool.map { "\(provider.displayName) · \($0)" } ?? provider.displayName
    case .none:
      return String(localized: "No provider")
    }
  }
}

struct DailyBulletItem: Identifiable, Codable, Equatable, Sendable {
  var id: UUID = UUID()
  var text: String
}

struct DailyStandupDraft: Codable, Equatable, Sendable {
  var highlightsTitle: String
  var highlights: [DailyBulletItem]
  var tasksTitle: String
  var tasks: [DailyBulletItem]
  var blockersTitle: String
  var blockersBody: String
  var generation: DailyStandupGenerationMetadata?

  static let `default` = DailyStandupDraft(
    highlightsTitle: "Yesterday's highlights",
    highlights: [DailyBulletItem(text: DailyStandupPlaceholder.notGeneratedMessage)],
    tasksTitle: "Today's tasks",
    tasks: [DailyBulletItem(text: DailyStandupPlaceholder.notGeneratedMessage)],
    blockersTitle: "Blockers",
    blockersBody: DailyStandupPlaceholder.notGeneratedMessage,
    generation: nil
  )

  static let todayPlaceholder = DailyStandupDraft(
    highlightsTitle: "Yesterday's highlights",
    highlights: [DailyBulletItem(text: DailyStandupPlaceholder.todayNotGeneratedMessage)],
    tasksTitle: "Today's tasks",
    tasks: [DailyBulletItem(text: DailyStandupPlaceholder.todayNotGeneratedMessage)],
    blockersTitle: "Blockers",
    blockersBody: DailyStandupPlaceholder.todayNotGeneratedMessage,
    generation: nil
  )

  static let insufficientHistory = DailyStandupDraft(
    highlightsTitle: "Recent highlights",
    highlights: [DailyBulletItem(text: DailyStandupPlaceholder.insufficientHistoryMessage)],
    tasksTitle: "Tasks",
    tasks: [DailyBulletItem(text: DailyStandupPlaceholder.insufficientHistoryMessage)],
    blockersTitle: "Blockers",
    blockersBody: DailyStandupPlaceholder.insufficientHistoryMessage,
    generation: nil
  )

  static let noProviderSelected = DailyStandupDraft(
    highlightsTitle: "Yesterday's highlights",
    highlights: [DailyBulletItem(text: DailyStandupPlaceholder.noProviderSelectedMessage)],
    tasksTitle: "Today's tasks",
    tasks: [DailyBulletItem(text: DailyStandupPlaceholder.noProviderSelectedMessage)],
    blockersTitle: "Blockers",
    blockersBody: DailyStandupPlaceholder.noProviderSelectedMessage,
    generation: nil
  )

  func encodedJSONString() -> String? {
    guard let data = try? JSONEncoder().encode(self) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  var hasGeneratedContent: Bool {
    !highlights.isEmpty || !tasks.isEmpty
      || !blockersBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

struct DailyRecapSourceDayCandidate: Equatable, Sendable {
  let dayString: String
  let startOfDay: Date
  let endOfDay: Date
}

enum DailyRecapSourceDayResolver {
  static func consumedSourceDays(from entries: [DailyStandupEntry]) -> Set<String> {
    entries.reduce(into: Set<String>()) { result, entry in
      guard
        let data = entry.payloadJSON.data(using: .utf8),
        let draft = try? JSONDecoder().decode(DailyStandupDraft.self, from: data),
        let sourceDay = draft.generation?.sourceDay?
          .trimmingCharacters(in: .whitespacesAndNewlines),
        !sourceDay.isEmpty
      else {
        return
      }

      result.insert(sourceDay)
    }
  }

  static func sourceDay(
    before targetStart: Date,
    lookbackWindowDays: Int,
    consumedSourceDays: Set<String>,
    hasMinimumActivity: (String) -> Bool
  ) -> DailyRecapSourceDayCandidate? {
    guard lookbackWindowDays > 0 else { return nil }

    let calendar = Calendar.current
    for offset in 1...lookbackWindowDays {
      guard
        let sourceStart = calendar.date(byAdding: .day, value: -offset, to: targetStart)
      else {
        continue
      }

      let dayString = DateFormatter.yyyyMMdd.string(from: sourceStart)
      guard !consumedSourceDays.contains(dayString),
        hasMinimumActivity(dayString),
        let sourceEnd = calendar.date(byAdding: .day, value: 1, to: sourceStart)
      else {
        continue
      }

      return DailyRecapSourceDayCandidate(
        dayString: dayString,
        startOfDay: sourceStart,
        endOfDay: sourceEnd
      )
    }

    return nil
  }
}
