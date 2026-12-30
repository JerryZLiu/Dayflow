import Foundation

/// Which OpenAI-style endpoint an OpenAI-compatible provider talks to.
enum OpenAICompatibleAPIStyle: String, Codable, CaseIterable, Sendable {
  case chatCompletions = "chat_completions"
  /// `POST /v1/responses`. Some gateways only serve reasoning models through this endpoint.
  case responses
}

/// Translates Dayflow's chat-completions requests to the OpenAI Responses API and back.
enum OpenAIResponsesAPI {
  /// The model's visible reply has to fit next to its reasoning, and OpenAI rejects
  /// `max_output_tokens` below 16, so the setup test asks for more than chat completions does.
  static let setupTestMaxOutputTokens = 512

  struct Request: Encodable {
    let model: String
    let input: [InputMessage]
    let max_output_tokens: Int
    let stream: Bool
    /// Screenshots should not be retained server-side for later retrieval.
    let store: Bool
    let reasoning: OllamaProvider.ChatRequest.Reasoning?
  }

  struct InputMessage: Encodable {
    let role: String
    let content: [InputContent]
  }

  struct InputContent: Encodable {
    let type: String
    let text: String?
    let image_url: String?

    static func text(_ value: String) -> InputContent {
      InputContent(type: "input_text", text: value, image_url: nil)
    }

    static func image(_ url: String) -> InputContent {
      InputContent(type: "input_image", text: nil, image_url: url)
    }
  }

  /// Builds the Responses endpoint from the same base URL users enter for chat completions.
  /// A base that already ends in `/responses` is used as-is.
  static func url(baseURL: String) -> URL? {
    let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if let components = URLComponents(string: trimmed), components.host != nil {
      var path = components.path
      while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
      if path.hasSuffix("/responses") {
        var normalized = components
        normalized.path = path
        return normalized.url
      }
    }

    let chatSuffix = "/chat/completions"
    guard let chatURL = LocalEndpointUtilities.chatCompletionsURL(baseURL: trimmed),
      var components = URLComponents(url: chatURL, resolvingAgainstBaseURL: false),
      components.path.hasSuffix(chatSuffix)
    else { return nil }
    components.path = String(components.path.dropLast(chatSuffix.count)) + "/responses"
    return components.url
  }

  /// Text parts become `input_text`, image URLs (including `data:` URLs) become `input_image`,
  /// `max_tokens` becomes `max_output_tokens`, and temperature is dropped because reasoning
  /// models served here reject it.
  static func makeRequest(from chat: OllamaProvider.ChatRequest) -> Request {
    Request(
      model: chat.model,
      input: chat.messages.map { message in
        InputMessage(
          role: message.role,
          content: message.content.compactMap { part in
            if let url = part.image_url?.url { return .image(url) }
            if let text = part.text { return .text(text) }
            return nil
          })
      },
      max_output_tokens: chat.max_tokens,
      stream: false,
      store: false,
      reasoning: chat.reasoning
    )
  }

  static func makeSetupTestRequest(model: String, prompt: String, imageDataURL: String)
    -> Request
  {
    Request(
      model: model,
      input: [InputMessage(role: "user", content: [.text(prompt), .image(imageDataURL)])],
      max_output_tokens: setupTestMaxOutputTokens,
      stream: false,
      store: false,
      reasoning: nil
    )
  }

  private struct Reply: Decodable {
    struct Item: Decodable {
      let type: String?
      let content: [Part]?
    }
    struct Part: Decodable {
      let type: String?
      let text: String?
    }

    let outputText: String?
    let output: [Item]?

    enum CodingKeys: String, CodingKey {
      case outputText = "output_text"
      case output
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      // Only some gateways send the SDK's `output_text` convenience field.
      outputText = try? container.decodeIfPresent(String.self, forKey: .outputText)
      output = try? container.decodeIfPresent([Item].self, forKey: .output)
    }
  }

  /// Returns the reply text, or nil when the response holds no visible text
  /// (for example, a reasoning-only or incomplete response).
  static func outputText(from data: Data) -> String? {
    guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
    if let text = reply.outputText,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return text
    }
    let messages = (reply.output ?? []).filter { $0.type == nil || $0.type == "message" }
    let parts: [Reply.Part] = messages.flatMap { $0.content ?? [] }
    let text = parts.filter { $0.type == "output_text" }.compactMap { $0.text }.joined()
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
  }
}
