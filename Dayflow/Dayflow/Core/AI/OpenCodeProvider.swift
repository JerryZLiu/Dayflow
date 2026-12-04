import Foundation

/// Timeline analysis through the OpenCode CLI.
///
/// The prompts, screenshot sampling, parsing and validation are the OpenAI-compatible
/// provider's. Only the transport differs: each request is handed to `opencode run`.
enum OpenCodeProvider {
  /// Placeholder endpoint. Nothing is ever sent to it; the CLI does the talking.
  private static let placeholderEndpoint = "opencode://cli"

  static func make(modelID: String) -> OpenAICompatibleProvider {
    let configuration = OpenAICompatibleRuntimeConfiguration(
      configuration: .init(preset: .custom, baseURL: placeholderEndpoint, modelID: modelID),
      bearerToken: nil,
      analyticsProvider: LLMProviderID.openCode.rawValue)
    return OpenAICompatibleProvider(configuration: configuration) { request, _, _ in
      try await complete(request)
    }
  }

  /// Runs one chat request through the CLI. Text is joined in order, with a marker where each
  /// image sat, and the images become files attached with `-f`.
  static func complete(_ request: OllamaProvider.ChatRequest) async throws -> String {
    let model = request.model
    return try await Task.detached(priority: .utility) {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DayflowOpenCodeFrames-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }

      let (prompt, imagePaths) = try flatten(request, imageDirectory: directory)
      return try OpenCodeCLI.run(prompt: prompt, imagePaths: imagePaths, model: model)
    }.value
  }

  static func flatten(
    _ request: OllamaProvider.ChatRequest, imageDirectory: URL
  ) throws -> (prompt: String, imagePaths: [String]) {
    var lines: [String] = []
    var imagePaths: [String] = []
    for message in request.messages {
      for part in message.content {
        if part.type == "image_url", let url = part.image_url?.url {
          let name = String(format: "frame_%02d.jpg", imagePaths.count + 1)
          let fileURL = imageDirectory.appendingPathComponent(name)
          try imageData(fromDataURL: url).write(to: fileURL, options: .atomic)
          imagePaths.append(fileURL.path)
          lines.append("[attached image: \(name)]")
        } else if let text = part.text {
          lines.append(text)
        }
      }
    }
    return (lines.joined(separator: "\n\n"), imagePaths)
  }

  static func imageData(fromDataURL value: String) throws -> Data {
    guard value.hasPrefix("data:"), let comma = value.firstIndex(of: ","),
      let data = Data(base64Encoded: String(value[value.index(after: comma)...]))
    else {
      throw NSError(
        domain: "OpenCodeCLI", code: 7,
        userInfo: [NSLocalizedDescriptionKey: "A screenshot could not be prepared for OpenCode."])
    }
    return data
  }
}
