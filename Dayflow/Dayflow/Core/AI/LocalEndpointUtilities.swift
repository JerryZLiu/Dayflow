import Foundation

enum LocalEndpointUtilities {
  static func isOpenAI(_ url: URL) -> Bool {
    url.host?.lowercased() == "api.openai.com"
  }

  /// Retry once only when the endpoint explicitly rejects a parameter we can adjust.
  static func sendChatRequest(
    _ request: URLRequest,
    send: (URLRequest) async throws -> (data: Data, response: URLResponse) = {
      try await URLSession.shared.data(for: $0)
    }
  ) async throws -> (Data, URLResponse) {
    let result = try await send(request)
    guard (result.response as? HTTPURLResponse)?.statusCode == 400,
      let json = try? JSONSerialization.jsonObject(with: result.data) as? [String: Any],
      let error = json["error"] as? [String: Any],
      let code = error["code"] as? String, let param = error["param"] as? String,
      let data = request.httpBody,
      var body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let value = body.removeValue(forKey: param)
    else { return result }

    switch (code, param) {
    case ("unsupported_parameter", "max_tokens"):
      body["max_completion_tokens"] = value
    case ("unsupported_parameter", "max_completion_tokens"):
      body["max_tokens"] = value
    case ("unsupported_parameter", "temperature"), ("unsupported_value", "temperature"):
      break  // Use the model's default.
    default:
      return result
    }
    var retry = request
    retry.httpBody = try JSONSerialization.data(withJSONObject: body)
    return try await send(retry)
  }

  /// Builds a chat-completions endpoint URL from a user-provided base URL.
  /// The base may already include `/v1` (e.g., https://openrouter.ai/api/v1) or a full `/v1/chat/completions` path.
  static func chatCompletionsURL(baseURL: String) -> URL? {
    let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard var components = URLComponents(string: trimmed) else { return nil }

    var normalizedPath = sanitize(components.path)
    let targetPath = "/v1/chat/completions"

    if normalizedPath.isEmpty {
      normalizedPath = targetPath
    } else if normalizedPath.hasSuffix(targetPath) {
      // already points to /v1/chat/completions – keep as-is
    } else if normalizedPath.hasSuffix("/v1") {
      normalizedPath.append(contentsOf: "/chat/completions")
    } else {
      if normalizedPath == "/" {
        normalizedPath = targetPath
      } else {
        normalizedPath.append(contentsOf: targetPath)
      }
    }

    if !normalizedPath.hasPrefix("/") {
      normalizedPath = "/" + normalizedPath
    }

    components.path = normalizedPath
    return components.url
  }

  private static func sanitize(_ path: String) -> String {
    guard !path.isEmpty else { return "" }
    var normalized = path
    while normalized.contains("//") {
      normalized = normalized.replacingOccurrences(of: "//", with: "/")
    }
    while normalized.count > 1 && normalized.hasSuffix("/") {
      normalized.removeLast()
    }
    return normalized
  }
}
