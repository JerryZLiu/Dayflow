//
//  AntigravityProvider.swift
//  Dayflow
//
//  Google Antigravity provider backed by the unmodified local `agy` CLI over
//  Agent Client Protocol (`agy acp --stdio`).
//

import Foundation

final class AntigravityProvider: TimelineOutputSupporting {
  let providerID: LLMProviderID = .antigravity

  private let preferredModelId: String?

  init(modelId: String? = nil) {
    self.preferredModelId = modelId
  }

  var resolvedModelId: String {
    preferredModelId ?? AntigravityModelPreference.load().modelId
  }

  /// Runs a lightweight deterministic connection test ("What is 2+2?") via
  /// `agy acp --stdio` using the configured Hydrogen model and cleans up its session.
  func testConnection() async throws -> (
    response: String, shellCommand: String, stderr: String
  ) {
    let modelId = resolvedModelId
    return try await runOnUtilityQueue {
      let session = try AntigravityACPSession.start(
        modelId: modelId,
        systemPromptAppend:
          "Answer the user directly in plain text. Never call any tools.",
        cleanupSessionOnClose: true
      )
      defer { session.close() }
      let turn = try session.prompt(
        String(localized: "What is 2+2? Answer with just the number."),
        timeoutSeconds: 45
      )
      return (turn.text, turn.shellCommand, turn.stderr)
    }
  }

  // MARK: - Helpers

  func runOnUtilityQueue<T: Sendable>(
    _ work: @escaping @Sendable () throws -> T
  ) async throws -> T {
    let task = Task.detached(priority: .utility) {
      try work()
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  static func combinedTokenUsage(_ first: TokenUsage?, _ second: TokenUsage?) -> TokenUsage? {
    guard let first else { return second }
    return first.adding(second)
  }

  func makeCtx(
    batchId: Int64?,
    operation: String,
    model: String,
    startedAt: Date,
    attempt: Int = 1
  ) -> LLMCallContext {
    LLMCallContext(
      batchId: batchId,
      callGroupId: nil,
      attempt: attempt,
      provider: "antigravity_acp",
      providerID: providerID.rawValue,
      model: model,
      operation: operation,
      requestMethod: nil,
      requestURL: nil,
      requestHeaders: nil,
      requestBody: nil,
      startedAt: startedAt
    )
  }

  func tokenHeaders(from usage: TokenUsage?) -> [String: String]? {
    guard let usage else { return nil }
    return [
      "x-usage-input": String(usage.input),
      "x-usage-cached-input": String(usage.cachedInput),
      "x-usage-cache-creation-input": String(usage.cacheCreationInput),
      "x-usage-output": String(usage.output),
    ]
  }

  func logSuccess(
    ctx: LLMCallContext,
    finishedAt: Date,
    stdout: String,
    stderr: String,
    usage: TokenUsage?
  ) {
    let separator = stdout.isEmpty || stderr.isEmpty ? "" : "\n\n[stderr]\n"
    let combined = stdout + separator + stderr
    let http = LLMHTTPInfo(
      httpStatus: nil,
      responseHeaders: tokenHeaders(from: usage),
      responseBody: combined.data(using: .utf8)
    )
    LLMLogger.logSuccess(ctx: ctx, http: http, finishedAt: finishedAt)
  }

  func logFailure(
    ctx: LLMCallContext,
    finishedAt: Date,
    error: Error,
    stdout: String? = nil,
    stderr: String? = nil,
    shellCommand: String? = nil,
    usage: TokenUsage? = nil
  ) {
    let out = stdout ?? ""
    let err = stderr ?? ""
    let sections = [
      out.isEmpty ? nil : out,
      err.isEmpty ? nil : "[stderr]\n" + err,
      shellCommand.map { "[command]\n" + $0 },
    ].compactMap { $0 }
    let combined = sections.joined(separator: "\n\n")
    let usageHeaders = tokenHeaders(from: usage)
    let http: LLMHTTPInfo? =
      combined.isEmpty && usageHeaders == nil
      ? nil
      : LLMHTTPInfo(
        httpStatus: nil,
        responseHeaders: usageHeaders,
        responseBody: combined.isEmpty ? nil : combined.data(using: .utf8)
      )
    LLMLogger.logFailure(
      ctx: ctx,
      http: http,
      finishedAt: finishedAt,
      errorDomain: "AntigravityACP",
      errorCode: (error as NSError).code,
      errorMessage: error.localizedDescription,
      failureStdout: stdout,
      failureStderr: stderr
    )
  }

  func makeLLMCall(start: Date, end: Date, input: String?, output: String?) -> LLMCall {
    LLMCall(timestamp: end, latency: end.timeIntervalSince(start), input: input, output: output)
  }

  // MARK: - JSON Card Parsing

  func parseCards(from output: String) throws -> [ActivityCardData] {
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    if let direct = decodeCards(from: trimmed) {
      return direct
    }

    // Strip markdown fences if the model wrapped its JSON output.
    let stripped = stripMarkdownCodeFences(trimmed)
    if stripped != trimmed, let fenced = decodeCards(from: stripped) {
      return fenced
    }

    // Scan for the first valid JSON array or envelope in the response.
    if let startIdx = stripped.firstIndex(where: { $0 == "[" || $0 == "{" }),
      let endIdx = stripped.lastIndex(where: { $0 == "]" || $0 == "}" }),
      startIdx <= endIdx
    {
      let candidate = String(stripped[startIdx...endIdx])
      if let extracted = decodeCards(from: candidate) {
        return extracted
      }
    }

    throw NSError(
      domain: "AntigravityProvider",
      code: -31,
      userInfo: [
        NSLocalizedDescriptionKey:
          "Antigravity returned non-JSON timeline cards: \(String(trimmed.prefix(300)))"
      ]
    )
  }

  private func decodeCards(from raw: String) -> [ActivityCardData]? {
    guard let data = raw.data(using: .utf8) else { return nil }
    let decoder = JSONDecoder()

    if let envelope = try? decoder.decode(AgentCLICardsEnvelope.self, from: data) {
      let cards: [ActivityCardData] = envelope.cards.compactMap { item in
        guard let start = item.normalizedStart, let end = item.normalizedEnd else { return nil }
        return ActivityCardData(
          startTime: start,
          endTime: end,
          category: item.category,
          subcategory: item.subcategory,
          title: item.title,
          summary: item.summary,
          detailedSummary: item.detailedSummary ?? item.summary,
          distractions: item.distractions,
          appSites: item.appSites
        )
      }
      if !cards.isEmpty { return cards }
    }

    if let direct = try? decoder.decode([ActivityCardData].self, from: data), !direct.isEmpty {
      return direct
    }

    return nil
  }

  func stripMarkdownCodeFences(_ text: String) -> String {
    let lines = text.components(separatedBy: .newlines)
    guard lines.count >= 2,
      lines.first?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true
    else {
      return text
    }
    var body = lines.dropFirst()
    if body.last?.trimmingCharacters(in: .whitespaces) == "```" {
      body = body.dropLast()
    }
    return body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
