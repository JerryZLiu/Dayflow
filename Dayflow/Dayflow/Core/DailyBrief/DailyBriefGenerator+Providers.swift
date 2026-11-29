//
//  DailyBriefGenerator+Providers.swift
//  Dayflow
//
//  Multi-provider support for the Daily brief:
//  - Claude Code: full brief (Docket on Opus + connectors, Extras on Haiku isolated).
//  - ChatGPT / Codex CLI: Extras (reading, news, completed yesterday) via `codex exec`
//    with live web search and strict JSON output schema.
//  - Gemini (BYOK): Extras via Gemini 4 Hydrogen (`thinkingLevel: MEDIUM`) with
//    Google Search grounding and URL context.
//

import Foundation

extension DailyBriefGenerator {
  /// Providers that can generate a Daily brief.
  enum Provider: String, CaseIterable, Sendable {
    case claude
    case chatGPT = "chatgpt"
    case gemini

    init?(llmProvider: LLMProviderID) {
      switch llmProvider {
      case .claude: self = .claude
      case .chatGPT: self = .chatGPT
      case .gemini: self = .gemini
      default: return nil
      }
    }

    var displayName: String {
      switch self {
      case .claude: return "Claude"
      case .chatGPT: return "Codex"
      case .gemini: return "Gemini"
      }
    }

    /// Which parts of the brief this provider runs. Claude runs both Docket and Extras;
    /// ChatGPT/Codex and Gemini run Extras (reading, industry news, completed yesterday).
    var parts: [Part] {
      switch self {
      case .claude: return [.docket, .extras]
      case .chatGPT, .gemini: return [.extras]
      }
    }

    var includesDocket: Bool {
      parts.contains(.docket)
    }
  }

  // MARK: - Provider models

  /// Codex extras primary (`gpt-6.2-sol` low: ~29s, 0 404s, strong taste) with fallback to
  /// `gpt-6-luna` medium if the account doesn't have access to `gpt-6.2-sol`.
  static let codexExtrasModel = "gpt-6.2-sol"
  static let codexExtrasReasoningEffort = "low"
  static let codexExtrasFallbackModel = "gpt-6-luna"
  static let codexExtrasFallbackReasoningEffort = "medium"

  static let codexSummaryModel = "gpt-6-luna"
  static let codexSummaryReasoningEffort = "low"

  /// Gemini extras runs on Gemini 4 Hydrogen at MEDIUM thinking (~$0.07/brief BYOK, 0 404s).
  /// LOW thinking hallucinated URL slugs in benchmarking and is intentionally avoided.
  static let geminiExtrasModel = GeminiModel.hydrogen.rawValue
  static let geminiExtrasThinkingLevel = "MEDIUM"
  static let geminiSummaryThinkingLevel = "LOW"

  /// Config overrides that lock down Codex Daily Brief runs to read-only web search only.
  static let codexExtrasConfigOverrides = [
    "features.shell_tool=false",
    "features.unified_exec=false",
    "features.apps=false",
    "features.plugins=false",
  ]

  // MARK: - Readiness

  /// nil when the chosen provider is ready to run the brief; otherwise a plain sentence saying why not.
  static func readinessProblem(for provider: Provider) -> String? {
    switch provider {
    case .claude:
      return claudeReadinessProblem()
    case .chatGPT:
      return codexReadinessProblem()
    case .gemini:
      return geminiReadinessProblem()
    }
  }

  static func codexReadinessProblem() -> String? {
    guard CodexExecutableResolver.shared.resolve() != nil else {
      return "Codex isn't installed on this Mac, so the brief can't run. "
        + "Install it with `npm install -g @openai/codex`, then run `codex login`."
    }
    return nil
  }

  static func geminiReadinessProblem() -> String? {
    let key = KeychainManager.shared.retrieve(for: "gemini")?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let key, !key.isEmpty else {
      return "Add your Gemini API key in Settings to run the Daily brief."
    }
    return nil
  }

  // MARK: - Prompt & schema adaptation

  /// Adapts Claude-centric tool names in the extras prompt for Codex or Gemini.
  /// Claude receives the prompt unchanged.
  static func adaptedExtrasPrompt(_ prompt: String, for provider: Provider) -> String {
    switch provider {
    case .claude:
      return prompt

    case .chatGPT:
      var adapted =
        prompt
        .replacingOccurrences(
          of:
            "For the web you have **WebSearch** and **WebFetch**. Open every link you plan to include with WebFetch",
          with:
            "You have live web search and page-opening tools only. Open every link you plan to include before citing it"
        )
        .replacingOccurrences(of: "with WebFetch", with: "by opening the page")
        .replacingOccurrences(
          of: "what WebFetch confirmed", with: "what you confirmed on the opened page"
        )
        .replacingOccurrences(of: "WebSearch calls", with: "web searches")
        .replacingOccurrences(
          of: "WebFetch the top 3–5 candidate URLs",
          with:
            "open the top 3–5 candidate URLs to verify they load (no 404s) and match your claims"
        )
      adapted +=
        "\n\nIMPORTANT: Never guess or reconstruct a URL from memory or a search snippet alone—verify it by opening the page. Return ONLY valid JSON matching the output schema."
      return adapted

    case .gemini:
      var adapted =
        prompt
        .replacingOccurrences(
          of:
            "For the web you have **WebSearch** and **WebFetch**. Open every link you plan to include with WebFetch",
          with:
            "You have **Google Search** and **URL context** only. Verify every link you plan to include with URL context / Google Search"
        )
        .replacingOccurrences(of: "with WebFetch", with: "with URL context / Google Search")
        .replacingOccurrences(
          of: "what WebFetch confirmed", with: "what you verified from the page"
        )
        .replacingOccurrences(of: "WebSearch calls", with: "Google Search queries")
        .replacingOccurrences(
          of: "WebFetch the top 3–5 candidate URLs",
          with: "verify the top 3–5 candidate URLs with URL context"
        )
      adapted +=
        "\n\nIMPORTANT URL RULE: Always output the real, direct canonical publisher URL "
        + "(e.g. https://emilkowal.ski/ui/great-animations), NEVER a google.com or vertexaisearch redirect URL. "
        + "Return ONLY valid JSON matching the schema."
      return adapted
    }
  }

  /// Converts a standard JSON Schema into OpenAI's strict structured-output subset:
  /// every property in every object is listed in `required`, and originally optional
  /// properties accept `null` (which Swift's JSONDecoder decodes as `nil`).
  static func strictOpenAISchema(_ schema: [String: Any]) -> [String: Any] {
    var result = schema
    let typeName = schema["type"] as? String

    if typeName == "object", let props = schema["properties"] as? [String: [String: Any]] {
      let originallyRequired = Set(schema["required"] as? [String] ?? [])
      var newProps: [String: Any] = [:]
      for (key, propSchema) in props {
        var transformed = strictOpenAISchema(propSchema)
        if !originallyRequired.contains(key) {
          transformed = makeNullable(transformed)
        }
        newProps[key] = transformed
      }
      result["properties"] = newProps
      result["required"] = Array(props.keys).sorted()
      result["additionalProperties"] = false
    } else if typeName == "array", let items = schema["items"] as? [String: Any] {
      result["items"] = strictOpenAISchema(items)
    }

    return result
  }

  private static func makeNullable(_ schema: [String: Any]) -> [String: Any] {
    var copy = schema
    if let singleType = copy["type"] as? String {
      if singleType != "null" {
        copy["type"] = [singleType, "null"]
      }
    } else if var types = copy["type"] as? [String], !types.contains("null") {
      types.append("null")
      copy["type"] = types
    }
    return copy
  }

  // MARK: - Running Codex

  static func runStructuredCodex(
    prompt: String,
    schema: [String: Any],
    workingDirectory: URL,
    timeoutSeconds: TimeInterval,
    transcriptURL: URL? = nil,
    tooLongMessage: String,
    webSearch: String = "live",
    model: String = DailyBriefGenerator.codexExtrasModel,
    reasoningEffort: String = DailyBriefGenerator.codexExtrasReasoningEffort,
    fallbackModel: String? = DailyBriefGenerator.codexExtrasFallbackModel,
    fallbackReasoningEffort: String? = DailyBriefGenerator.codexExtrasFallbackReasoningEffort
  ) throws -> StructuredClaudeResult {
    let schemaURL = workingDirectory.appendingPathComponent(
      "codex_schema_\(UUID().uuidString).json")
    let strictSchema = strictOpenAISchema(schema)
    do {
      try jsonString(strictSchema).write(to: schemaURL, atomically: true, encoding: .utf8)
    } catch {
      throw GenerationError(message: "Dayflow couldn't prepare Codex's output schema.")
    }
    defer { try? FileManager.default.removeItem(at: schemaURL) }

    let runner = ChatCLIProcessRunner()
    let options = CodexCLIExecutionOptions(
      webSearch: webSearch,
      sandbox: "read-only",
      outputSchemaPath: schemaURL.path,
      ignoreRules: true
    )

    func invoke(model activeModel: String, effort activeEffort: String) throws -> ChatCLIRunResult {
      do {
        return try runner.run(
          tool: .codex,
          prompt: prompt,
          workingDirectory: workingDirectory,
          model: activeModel,
          reasoningEffort: activeEffort,
          codexConfigOverrides: codexExtrasConfigOverrides,
          codexOptions: options,
          timeoutSeconds: timeoutSeconds
        )
      } catch let error as NSError where error.domain == "ChatCLI" && error.code == -3 {
        throw GenerationError(message: tooLongMessage)
      } catch {
        throw GenerationError(
          message: friendlyMessage(for: error.localizedDescription, provider: .chatGPT))
      }
    }

    var activeModel = model
    var run = try invoke(model: activeModel, effort: reasoningEffort)

    if run.exitCode != 0,
      let fallbackModel,
      fallbackModel != activeModel,
      shouldFallbackCodexModel(model: activeModel, stderr: run.stderr, stdout: run.stdout)
    {
      let nextEffort = fallbackReasoningEffort ?? reasoningEffort
      print("[DailyBrief] Codex model \(activeModel) unavailable; retrying with \(fallbackModel)")
      CodexProvider.recordModelFallback(
        from: activeModel, to: fallbackModel, operation: "daily_brief")
      activeModel = fallbackModel
      run = try invoke(model: activeModel, effort: nextEffort)
    }

    if let transcriptURL {
      writeCodexTranscript(
        prompt: prompt, rawStdout: run.rawStdout, stderr: run.stderr, to: transcriptURL)
    }

    let apiSeconds = run.finishedAt.timeIntervalSince(run.startedAt)
    if run.exitCode == 0, let data = jsonObjectData(in: run.stdout, runner: runner) {
      let stats = parseCodexStats(
        rawStdout: run.rawStdout, model: activeModel, apiSeconds: apiSeconds)
      return StructuredClaudeResult(json: data, stats: stats)
    }

    print(
      "[DailyBrief] Codex run failed. exit=\(run.exitCode) model=\(activeModel) "
        + "stdout=\(run.stdout.prefix(500)) stderr=\(run.stderr.suffix(500))")
    let rawMessage =
      [run.stderr, run.stdout]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty } ?? ""
    throw GenerationError(message: friendlyMessage(for: rawMessage, provider: .chatGPT))
  }

  private static func shouldFallbackCodexModel(model: String, stderr: String, stdout: String)
    -> Bool
  {
    let combined = [stderr, stdout].joined(separator: "\n")
    let error = NSError(
      domain: "CodexProvider", code: -1, userInfo: [NSLocalizedDescriptionKey: combined])
    if CodexProvider.availabilityFallback(for: model, error: error, stderr: stderr) != nil {
      return true
    }
    let lower = combined.lowercased()
    return lower.contains("model_not_found") || lower.contains("unsupported_model")
      || lower.contains("not supported when using codex")
      || (lower.contains("model")
        && (lower.contains("not available") || lower.contains("does not exist")))
  }

  /// Parses `codex exec --json` JSONL events into DailyBriefRunStats.
  static func parseCodexStats(rawStdout: String, model: String, apiSeconds: TimeInterval)
    -> DailyBriefRunStats
  {
    var stats = DailyBriefRunStats()
    stats.provider = Provider.chatGPT.rawValue
    stats.model = model
    stats.apiSeconds = apiSeconds

    var totalInput = 0
    var totalCached = 0
    var totalOutput = 0
    var turns = 0
    var toolCalls: [String: Int] = [:]

    for line in rawStdout.split(whereSeparator: \.isNewline) {
      guard let data = String(line).data(using: .utf8),
        let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let type = event["type"] as? String
      else { continue }

      if type == "turn.completed", let usage = event["usage"] as? [String: Any] {
        turns += 1
        let input = (usage["input_tokens"] as? NSNumber)?.intValue ?? 0
        let cached = (usage["cached_input_tokens"] as? NSNumber)?.intValue ?? 0
        let output = (usage["output_tokens"] as? NSNumber)?.intValue ?? 0
        totalInput += max(0, input - cached)
        totalCached += cached
        totalOutput += output
      } else if type == "item.completed",
        let item = event["item"] as? [String: Any],
        item["type"] as? String == "web_search"
      {
        let actionType = (item["action"] as? [String: Any])?["type"] as? String ?? "search"
        let toolName = actionType == "open_page" ? "OpenPage" : "WebSearch"
        toolCalls[toolName, default: 0] += 1
      }
    }

    if turns > 0 {
      stats.numTurns = turns
      stats.inputTokens = totalInput
      stats.cacheReadTokens = totalCached
      stats.outputTokens = totalOutput
      let rates = codexTokenRatesUSDPerMillion(for: model)
      let cost =
        (Double(totalInput) * rates.input
          + Double(totalCached) * rates.cached
          + Double(totalOutput) * rates.output) / 1_000_000.0
      stats.costUSD = cost
      stats.modelCosts = [model: cost]
    }
    stats.toolCalls = toolCalls.isEmpty ? nil : toolCalls
    return stats
  }

  private static func codexTokenRatesUSDPerMillion(for model: String) -> (
    input: Double, cached: Double, output: Double
  ) {
    let lower = model.lowercased()
    if lower.contains("luna") {
      return (0.10, 0.01, 0.50)
    }
    // gpt-6.2-sol / gpt-6.1-sol
    return (2.00, 0.10, 10.00)
  }

  private static func writeCodexTranscript(
    prompt: String, rawStdout: String, stderr: String, to url: URL
  ) {
    var sections: [String] = ["# Prompt\n\n" + prompt]
    var parsedAny = false

    for line in rawStdout.split(whereSeparator: \.isNewline) {
      guard let data = String(line).data(using: .utf8),
        let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let type = event["type"] as? String
      else { continue }
      parsedAny = true

      switch type {
      case "item.completed":
        guard let item = event["item"] as? [String: Any],
          let itemType = item["type"] as? String
        else { continue }
        switch itemType {
        case "reasoning":
          if let text = item["text"] as? String, !text.isEmpty {
            sections.append("## Codex (reasoning)\n\n" + text)
          }
        case "web_search":
          let query = item["query"] as? String ?? ""
          let action = item["action"] as? [String: Any]
          let actionType = action?["type"] as? String ?? "search"
          let target = (action?["url"] as? String) ?? query
          sections.append("## Tool call: web_search (\(actionType))\n\n" + target)
        case "agent_message":
          if let text = item["text"] as? String, !text.isEmpty {
            sections.append("# Result\n\n" + text)
          }
        default:
          continue
        }
      case "error", "turn.failed":
        let message =
          (event["error"] as? [String: Any])?["message"] as? String
          ?? (event["message"] as? String) ?? ""
        if !message.isEmpty {
          sections.append("# Error\n\n" + message)
        }
      default:
        continue
      }
    }

    if !parsedAny && !rawStdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      sections.append("# Raw output\n\n" + rawStdout)
    }
    let trimmedErr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedErr.isEmpty {
      sections.append("# stderr\n\n" + trimmedErr)
    }

    let text = sections.joined(separator: "\n\n---\n\n") + "\n"
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? text.write(to: url, atomically: true, encoding: .utf8)
  }

  // MARK: - Running Gemini (Hydrogen)

  static func runStructuredGemini(
    prompt: String,
    schema: [String: Any],
    timeoutSeconds: TimeInterval = 180,
    transcriptURL: URL? = nil,
    tooLongMessage: String,
    tools: [[String: Any]] = [["google_search": [:]], ["url_context": [:]]],
    model: String = DailyBriefGenerator.geminiExtrasModel,
    thinkingLevel: String = DailyBriefGenerator.geminiExtrasThinkingLevel
  ) throws -> StructuredClaudeResult {
    guard
      let rawKey = KeychainManager.shared.retrieve(for: "gemini")?
        .components(separatedBy: .whitespacesAndNewlines).joined(),
      !rawKey.isEmpty
    else {
      throw GenerationError(message: "Add your Gemini API key in Settings to run the Daily brief.")
    }

    guard
      let endpoint = URL(
        string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")
    else {
      throw GenerationError(message: "Dayflow couldn't build the Gemini request URL.")
    }

    var includeResponseSchema = true
    let maxAttempts = 3
    var lastError: GenerationError?
    let startedAt = Date()

    for attempt in 1...maxAttempts {
      var generationConfig: [String: Any] = [
        "thinkingConfig": ["thinkingLevel": thinkingLevel]
      ]
      if includeResponseSchema {
        generationConfig["responseMimeType"] = "application/json"
        generationConfig["responseJsonSchema"] = schema
      }

      var body: [String: Any] = [
        "contents": [["role": "user", "parts": [["text": prompt]]]],
        "generationConfig": generationConfig,
      ]
      if !tools.isEmpty {
        body["tools"] = tools
      }

      let bodyData: Data
      do {
        bodyData = try JSONSerialization.data(withJSONObject: body)
      } catch {
        throw GenerationError(message: "Dayflow couldn't encode the Gemini request.")
      }

      var request = URLRequest(url: endpoint, timeoutInterval: timeoutSeconds)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue(rawKey, forHTTPHeaderField: "x-goog-api-key")
      request.httpBody = bodyData

      let response = blockingHTTPPost(request, timeoutSeconds: timeoutSeconds)
      if response.timedOut {
        if attempt < maxAttempts {
          Thread.sleep(forTimeInterval: TimeInterval(attempt * 3))
          continue
        }
        throw GenerationError(message: tooLongMessage)
      }
      if let transportError = response.error {
        lastError = GenerationError(
          message: friendlyMessage(for: transportError.localizedDescription, provider: .gemini))
        if attempt < maxAttempts {
          Thread.sleep(forTimeInterval: TimeInterval(attempt * 3))
          continue
        }
        throw lastError!
      }

      let statusCode = response.statusCode ?? 0
      let responseData = response.data ?? Data()
      let responseBodyText = String(data: responseData, encoding: .utf8) ?? ""

      if statusCode >= 400 {
        // If Gemini rejects responseJsonSchema alongside tools, fall back once to prompt-enforced JSON.
        if statusCode == 400 && includeResponseSchema
          && !isGeminiGroundingOrBillingError(responseBodyText)
        {
          includeResponseSchema = false
          continue
        }
        if (statusCode == 500 || statusCode == 503) && attempt < maxAttempts {
          Thread.sleep(forTimeInterval: TimeInterval(attempt * 4))
          continue
        }
        print(
          "[DailyBrief] Gemini run failed. status=\(statusCode) model=\(model) "
            + "body=\(responseBodyText.prefix(500))")
        if let transcriptURL {
          writeGeminiTranscript(
            prompt: prompt, responseJSON: nil,
            rawText: "HTTP \(statusCode)\n\n\(responseBodyText)", to: transcriptURL)
        }
        throw GenerationError(
          message: friendlyGeminiError(statusCode: statusCode, body: responseBodyText))
      }

      guard
        let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any]
      else {
        throw GenerationError(
          message: "Gemini's answer came back in an unexpected shape. Try again.")
      }

      let rawText = extractGeminiAnswerText(from: json)
      if let transcriptURL {
        writeGeminiTranscript(
          prompt: prompt, responseJSON: json, rawText: rawText, to: transcriptURL)
      }

      let runner = ChatCLIProcessRunner()
      guard let answerData = jsonObjectData(in: rawText, runner: runner) else {
        print("[DailyBrief] Gemini answer wasn't valid JSON: \(rawText.prefix(500))")
        throw GenerationError(
          message: "Gemini's answer came back in an unexpected shape. Try again.")
      }

      let apiSeconds = Date().timeIntervalSince(startedAt)
      let stats = parseGeminiStats(responseJSON: json, model: model, apiSeconds: apiSeconds)
      return StructuredClaudeResult(json: answerData, stats: stats)
    }

    throw lastError ?? GenerationError(message: "Gemini couldn't finish the brief. Try again.")
  }

  /// Concatenates non-thought text parts from Gemini's first candidate.
  static func extractGeminiAnswerText(from responseJSON: [String: Any]) -> String {
    guard let candidates = responseJSON["candidates"] as? [[String: Any]],
      let first = candidates.first,
      let content = first["content"] as? [String: Any],
      let parts = content["parts"] as? [[String: Any]]
    else { return "" }

    return parts.compactMap { part -> String? in
      if (part["thought"] as? Bool) == true { return nil }
      return part["text"] as? String
    }.joined()
  }

  /// Parses Gemini `usageMetadata`, `groundingMetadata`, and `urlContextMetadata` into stats.
  static func parseGeminiStats(
    responseJSON: [String: Any], model: String, apiSeconds: TimeInterval
  ) -> DailyBriefRunStats {
    var stats = DailyBriefRunStats()
    stats.provider = Provider.gemini.rawValue
    stats.model = (responseJSON["modelVersion"] as? String) ?? model
    stats.apiSeconds = apiSeconds
    stats.numTurns = 1

    if let usage = responseJSON["usageMetadata"] as? [String: Any] {
      let promptTokens = (usage["promptTokenCount"] as? NSNumber)?.intValue ?? 0
      let toolPromptTokens = (usage["toolUsePromptTokenCount"] as? NSNumber)?.intValue ?? 0
      let cachedTokens = (usage["cachedContentTokenCount"] as? NSNumber)?.intValue ?? 0
      let candidateTokens = (usage["candidatesTokenCount"] as? NSNumber)?.intValue ?? 0
      let thoughtTokens = (usage["thoughtsTokenCount"] as? NSNumber)?.intValue ?? 0

      let totalInput = promptTokens + toolPromptTokens
      let uncachedInput = max(0, totalInput - cachedTokens)
      let totalOutput = candidateTokens + thoughtTokens

      stats.inputTokens = uncachedInput
      stats.cacheReadTokens = cachedTokens > 0 ? cachedTokens : nil
      stats.outputTokens = totalOutput

      // Gemini 4 Hydrogen paid-tier token pricing ($1.50/M in, $0.075/M cached, $7.50/M out incl. thinking).
      // BYOK users get 5,000 free Google Search requests/month (~200/mo used = $0 search fee).
      let tokenCost =
        (Double(uncachedInput) * 1.50
          + Double(cachedTokens) * 0.075
          + Double(totalOutput) * 7.50) / 1_000_000.0
      stats.costUSD = tokenCost
      stats.modelCosts = [stats.model ?? model: tokenCost]
    }

    var toolCalls: [String: Int] = [:]
    if let first = (responseJSON["candidates"] as? [[String: Any]])?.first {
      if let grounding = first["groundingMetadata"] as? [String: Any],
        let queries = grounding["webSearchQueries"] as? [String], !queries.isEmpty
      {
        toolCalls["GoogleSearch"] = queries.count
      }
      if let urlCtx = first["urlContextMetadata"] as? [String: Any],
        let metas = urlCtx["urlMetadata"] as? [[String: Any]], !metas.isEmpty
      {
        toolCalls["URLContext"] = metas.count
      }
    }
    stats.toolCalls = toolCalls.isEmpty ? nil : toolCalls
    return stats
  }

  private static func writeGeminiTranscript(
    prompt: String, responseJSON: [String: Any]?, rawText: String, to url: URL
  ) {
    var sections: [String] = ["# Prompt\n\n" + prompt]

    if let responseJSON {
      var metaLines = ["# Gemini response"]
      if let modelVersion = responseJSON["modelVersion"] as? String {
        metaLines.append("model: \(modelVersion)")
      }
      if let usage = responseJSON["usageMetadata"] {
        metaLines.append("usage: " + prettyJSON(usage))
      }
      sections.append(metaLines.joined(separator: "\n"))

      if let first = (responseJSON["candidates"] as? [[String: Any]])?.first {
        if let grounding = first["groundingMetadata"] as? [String: Any],
          let queries = grounding["webSearchQueries"] as? [String], !queries.isEmpty
        {
          sections.append(
            "## Google Search queries\n\n" + queries.map { "- \($0)" }.joined(separator: "\n"))
        }
        if let urlCtx = first["urlContextMetadata"] as? [String: Any],
          let metas = urlCtx["urlMetadata"] as? [[String: Any]], !metas.isEmpty
        {
          let lines = metas.compactMap { meta -> String? in
            guard let retrieved = meta["retrievedUrl"] as? String else { return nil }
            let status = meta["urlRetrievalStatus"] as? String ?? ""
            return "- \(retrieved) (\(status))"
          }
          if !lines.isEmpty {
            sections.append("## URL context\n\n" + lines.joined(separator: "\n"))
          }
        }
      }
    }

    sections.append("# Result\n\n" + rawText)

    let text = sections.joined(separator: "\n\n---\n\n") + "\n"
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? text.write(to: url, atomically: true, encoding: .utf8)
  }

  private final class HTTPPostBox: @unchecked Sendable {
    var data: Data?
    var statusCode: Int?
    var error: Error?
  }

  private static func blockingHTTPPost(_ request: URLRequest, timeoutSeconds: TimeInterval) -> (
    data: Data?, statusCode: Int?, error: Error?, timedOut: Bool
  ) {
    let box = HTTPPostBox()
    let semaphore = DispatchSemaphore(value: 0)
    let task = URLSession.shared.dataTask(with: request) { data, response, error in
      box.data = data
      box.statusCode = (response as? HTTPURLResponse)?.statusCode
      box.error = error
      semaphore.signal()
    }
    task.resume()
    if semaphore.wait(timeout: .now() + timeoutSeconds + 5) == .timedOut {
      task.cancel()
      return (nil, nil, nil, true)
    }
    return (box.data, box.statusCode, box.error, false)
  }

  private static func isGeminiGroundingOrBillingError(_ body: String) -> Bool {
    let lower = body.lowercased()
    return lower.contains("grounding") || lower.contains("google_search")
      || lower.contains("billing") || lower.contains("free tier")
  }

  private static func friendlyGeminiError(statusCode: Int, body: String) -> String {
    let lower = body.lowercased()
    if isGeminiGroundingOrBillingError(body)
      && (statusCode == 400 || statusCode == 403 || statusCode == 429)
    {
      return
        "Gemini web search requires a paid-tier Gemini API key. Enable billing in Google AI Studio, then try again."
    }
    switch statusCode {
    case 401, 403:
      if lower.contains("api key") || lower.contains("api_key") || lower.contains("permission") {
        return "Your Gemini API key was rejected. Check it in Settings, then try again."
      }
      return
        "Your Gemini API key doesn't have permission for this model. Check Google AI Studio, then try again."
    case 429:
      return "Your Gemini API key hit its rate or quota limit. Try again in a bit."
    case 404:
      return "Your Gemini API key can't access Gemini 4 Hydrogen yet. Try again later."
    case 500, 502, 503, 504:
      return "Dayflow couldn't reach Gemini. Try again in a bit."
    default:
      return "Gemini couldn't finish the brief. Try again."
    }
  }

  /// Provider-aware plain-English error message.
  static func friendlyMessage(for raw: String, provider: Provider) -> String {
    switch provider {
    case .claude:
      return friendlyMessage(for: raw)
    case .chatGPT:
      let error = NSError(
        domain: "DailyBrief", code: 0, userInfo: [NSLocalizedDescriptionKey: raw])
      switch TimelineFailureClassifier.classify(error).kind {
      case .usageLimitHit:
        return "Codex hit its usage limit. Try again after it resets."
      case .providerLoginExpired:
        return "Codex isn't signed in. Open Terminal and run `codex login`."
      case .cliNotInstalled:
        return "Dayflow couldn't find Codex on this Mac."
      case .outOfCredits, .paymentPastDue, .apiKeyProblem, .accountBlocked:
        return
          "Your ChatGPT or Codex account has a billing or access issue, so the brief couldn't run."
      case .modelMisconfigured:
        return "Your Codex account doesn't have access to the model the brief needs."
      case .transient:
        return "Dayflow couldn't reach Codex. Try again in a bit."
      case .modelFlaky:
        return "Codex's answer came back in an unexpected shape. Try again."
      default:
        return "Codex couldn't finish the brief. Try again."
      }
    case .gemini:
      if isGeminiGroundingOrBillingError(raw) {
        return
          "Gemini web search requires a paid-tier Gemini API key. Enable billing in Google AI Studio, then try again."
      }
      return "Dayflow couldn't reach Gemini. Try again in a bit."
    }
  }
}
