import Foundation

/// Timeline analysis through the GitHub Copilot CLI.
///
/// The prompts, screenshot sampling, parsing and validation are the OpenAI-compatible
/// provider's. Only the transport differs: each request is handed to `copilot -p`.
enum CopilotProvider {
  /// Placeholder endpoint. Nothing is ever sent to it; the CLI does the talking.
  private static let placeholderEndpoint = "copilot://cli"
  /// The request model field must be non-empty; this stands for "the CLI's default".
  static let defaultModelLabel = "copilot-default"

  static func make(modelID: String) -> OpenAICompatibleProvider {
    let configuration = OpenAICompatibleRuntimeConfiguration(
      configuration: .init(
        preset: .custom, baseURL: placeholderEndpoint,
        modelID: modelID.isEmpty ? defaultModelLabel : modelID),
      bearerToken: nil,
      analyticsProvider: LLMProviderID.copilot.rawValue)
    return OpenAICompatibleProvider(configuration: configuration) { request, _, _ in
      try await complete(request)
    }
  }

  static func complete(_ request: OllamaProvider.ChatRequest) async throws -> String {
    let model = request.model == defaultModelLabel ? "" : request.model
    return try await Task.detached(priority: .utility) {
      let (prompt, images) = try flatten(request)
      return try CopilotCLI.run(prompt: prompt, images: images, model: model)
    }.value
  }

  /// Text joined in order with a marker where each image sat; images as raw bytes, in the
  /// same order as the `--attachment` flags.
  static func flatten(_ request: OllamaProvider.ChatRequest) throws -> (
    prompt: String, images: [Data]
  ) {
    var lines: [String] = []
    var images: [Data] = []
    for message in request.messages {
      for part in message.content {
        if part.type == "image_url", let url = part.image_url?.url {
          images.append(try imageData(fromDataURL: url))
          lines.append("[attached image \(images.count)]")
        } else if let text = part.text {
          lines.append(text)
        }
      }
    }
    return (lines.joined(separator: "\n\n"), images)
  }

  static func imageData(fromDataURL value: String) throws -> Data {
    guard value.hasPrefix("data:"), let comma = value.firstIndex(of: ","),
      let data = Data(base64Encoded: String(value[value.index(after: comma)...]))
    else {
      throw NSError(
        domain: "CopilotCLI", code: 7,
        userInfo: [
          NSLocalizedDescriptionKey: "A screenshot could not be prepared for GitHub Copilot."
        ])
    }
    return data
  }
}
