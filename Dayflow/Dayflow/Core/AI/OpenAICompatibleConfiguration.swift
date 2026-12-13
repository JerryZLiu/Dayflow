import Foundation

enum OpenAICompatiblePreset: String, Codable, CaseIterable {
  case openRouter = "openrouter"
  case custom
}

struct OpenAICompatibleConfiguration: Codable, Equatable {
  static let openRouterBaseURL = "https://openrouter.ai/api/v1"

  let preset: OpenAICompatiblePreset
  let baseURL: String
  let modelID: String
  let omitTemperature: Bool
  let apiStyle: OpenAICompatibleAPIStyle

  init(
    preset: OpenAICompatiblePreset, baseURL: String, modelID: String,
    omitTemperature: Bool = false,
    apiStyle: OpenAICompatibleAPIStyle = .chatCompletions
  ) {
    self.preset = preset
    self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    self.modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    self.omitTemperature = omitTemperature
    self.apiStyle = apiStyle
  }

  private enum CodingKeys: String, CodingKey {
    case preset, baseURL, modelID, omitTemperature, apiStyle
  }

  /// Configurations saved before these options existed decode with their defaults.
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      preset: try container.decode(OpenAICompatiblePreset.self, forKey: .preset),
      baseURL: try container.decode(String.self, forKey: .baseURL),
      modelID: try container.decode(String.self, forKey: .modelID),
      omitTemperature: try container.decodeIfPresent(Bool.self, forKey: .omitTemperature) ?? false,
      apiStyle: try container.decodeIfPresent(OpenAICompatibleAPIStyle.self, forKey: .apiStyle)
        ?? .chatCompletions
    )
  }

  static func openRouter(modelID: String = "") -> OpenAICompatibleConfiguration {
    OpenAICompatibleConfiguration(
      preset: .openRouter,
      baseURL: openRouterBaseURL,
      modelID: modelID
    )
  }

  var chatCompletionsURL: URL? {
    LocalEndpointUtilities.chatCompletionsURL(baseURL: baseURL)
  }

  var requestURL: URL? {
    switch apiStyle {
    case .chatCompletions: return chatCompletionsURL
    case .responses: return OpenAIResponsesAPI.url(baseURL: baseURL)
    }
  }

  var isComplete: Bool {
    !baseURL.isEmpty && !modelID.isEmpty && requestURL != nil
  }
}

enum OpenAICompatiblePreferences {
  static let keychainProvider = "openai_compatible"
  private static let configurationKey = "llmOpenAICompatibleConfigurationV1"

  static func load(from defaults: UserDefaults = .standard) -> OpenAICompatibleConfiguration? {
    guard let data = defaults.data(forKey: configurationKey) else { return nil }
    return try? JSONDecoder().decode(OpenAICompatibleConfiguration.self, from: data)
  }

  static func runtimeConfiguration(
    from defaults: UserDefaults = .standard,
    retrieveCredential: (String) -> String? = { KeychainManager.shared.retrieve(for: $0) }
  ) -> OpenAICompatibleRuntimeConfiguration? {
    guard let configuration = load(from: defaults), configuration.isComplete else { return nil }
    return OpenAICompatibleRuntimeConfiguration(
      configuration: configuration,
      bearerToken: retrieveCredential(keychainProvider)
    )
  }

  @discardableResult
  static func save(
    _ configuration: OpenAICompatibleConfiguration,
    to defaults: UserDefaults = .standard
  ) -> Bool {
    guard let data = try? JSONEncoder().encode(configuration) else { return false }
    let previousValue = defaults.object(forKey: configurationKey)
    defaults.set(data, forKey: configurationKey)
    guard load(from: defaults) == configuration else {
      if let previousValue {
        defaults.set(previousValue, forKey: configurationKey)
      } else {
        defaults.removeObject(forKey: configurationKey)
      }
      return false
    }
    return true
  }

  static func reset(in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: configurationKey)
  }
}

struct OpenAICompatibleRuntimeConfiguration: Sendable {
  let endpoint: String
  let modelID: String
  let apiStyle: OpenAICompatibleAPIStyle
  let bearerToken: String?
  let analyticsProvider: String
  let omitTemperature: Bool

  init(
    configuration: OpenAICompatibleConfiguration,
    bearerToken: String?,
    analyticsProvider: String = OpenAICompatiblePreferences.keychainProvider
  ) {
    endpoint = configuration.baseURL
    modelID = configuration.modelID
    omitTemperature = configuration.omitTemperature
    apiStyle = configuration.apiStyle

    let trimmedToken = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.bearerToken = trimmedToken.isEmpty ? nil : trimmedToken

    let trimmedProvider = analyticsProvider.trimmingCharacters(in: .whitespacesAndNewlines)
    self.analyticsProvider =
      trimmedProvider.isEmpty
      ? OpenAICompatiblePreferences.keychainProvider
      : trimmedProvider
  }
}
