//
//  AntigravityProvider+Timeline.swift
//  Dayflow
//

import Foundation

extension AntigravityProvider {
  private static var timelineFrameMaxHeight: Int { 1080 }
  private static var timelineMaxAttempts: Int { 3 }

  private static let oneStepTimelineSystemPrompt =
    "You turn ordered screenshots of a computer screen into timeline cards. "
    + "The screenshots are attached directly to the user message, each labeled with its time. "
    + "Treat the screenshot pixels as authoritative. "
    + "NEVER call any tools, NEVER read or write files, and NEVER run shell commands. "
    + "Return ONLY the JSON requested by the user."

  private static let cardGenerationSystemPrompt =
    "You summarize timestamped screen observations into Dayflow timeline cards. "
    + "NEVER call any tools. Return ONLY the JSON requested by the user."

  private static let transcriptionSystemPrompt =
    "You transcribe ordered computer screenshots into factual time-bounded activity observations. "
    + "The screenshots are attached directly to the user message. "
    + "NEVER call any tools. Return ONLY the JSON requested by the user."

  // MARK: - One-step Timeline Generation

  /// Sends the batch's screenshots inline via ACP `image` blocks and generates
  /// timeline cards in one call, retrying validation errors in the same warm ACP
  /// session without re-uploading images.
  func generateTimeline(
    screenshots: [Screenshot],
    context: ActivityGenerationContext,
    batchId: Int64?
  ) async throws -> (
    cards: [ActivityCardData],
    observations: [Observation],
    rewriteSpan: Range<Int>?,
    log: LLMCall
  ) {
    guard !screenshots.isEmpty else {
      throw NSError(
        domain: "AntigravityProvider",
        code: -96,
        userInfo: [NSLocalizedDescriptionKey: "No screenshots to generate a timeline from"]
      )
    }

    let callStart = Date()
    let model = resolvedModelId
    var lastTurn: AntigravityACPTurnResult?
    var accumulatedUsage: TokenUsage?
    var attempt = 1

    do {
      let frames = try await OneStepTimelineFrames.write(
        screenshots,
        maxHeight: Self.timelineFrameMaxHeight,
        directoryPrefix: "Dayflow-antigravity-timeline"
      )
      defer { frames.cleanup() }

      let window = Observation(
        id: nil,
        batchId: batchId ?? -1,
        startTs: frames.windowStart,
        endTs: frames.windowEnd,
        observation: "",
        metadata: nil,
        llmModel: model,
        createdAt: Date()
      )
      let previousCards = context.existingCards
      let accessibilityLog = await OneStepTimelineAccessibilityLog.load(
        windowStart: frames.windowStart,
        windowEnd: frames.windowEnd,
        batchId: batchId
      )
      let prompt = buildTimelinePrompt(
        frames: frames,
        previousCards: previousCards,
        categories: context.categories,
        accessibilityLog: accessibilityLog
      )
      let inlineImages = timelineInlineImages(frames: frames)

      let session = try await runOnUtilityQueue {
        try AntigravityACPSession.start(
          modelId: model,
          systemPromptAppend: Self.oneStepTimelineSystemPrompt,
          cleanupSessionOnClose: true
        )
      }
      defer {
        Task.detached(priority: .utility) {
          session.close()
        }
      }

      var currentPrompt = prompt

      for currentAttempt in 1...Self.timelineMaxAttempts {
        attempt = currentAttempt
        let turnImages = currentAttempt == 1 ? inlineImages : []
        let turnPrompt = currentPrompt
        let turn = try await runOnUtilityQueue {
          try session.prompt(turnPrompt, images: turnImages)
        }
        lastTurn = turn
        accumulatedUsage = Self.combinedTokenUsage(accumulatedUsage, turn.usage)

        let cards: [ActivityCardData]
        do {
          cards = try validatedTimelineCards(
            from: turn.text,
            previousCards: previousCards,
            window: window,
            categories: context.categories,
            batchId: batchId,
            model: model,
            attempt: attempt
          )
        } catch {
          guard currentAttempt < Self.timelineMaxAttempts else { throw error }
          currentPrompt = buildTimelineCorrectionPrompt(
            validationError: error.localizedDescription,
            windowStart: formatTimestampForPrompt(frames.windowStart),
            windowEnd: formatTimestampForPrompt(frames.windowEnd)
          )
          print(
            "[AntigravityProvider] Timeline output failed validation (attempt \(attempt)); continuing ACP session"
          )
          continue
        }

        let observations = OneStepTimelineObservations.make(
          from: cards,
          windowStart: frames.windowStart,
          windowEnd: frames.windowEnd,
          batchId: batchId,
          model: model
        )
        logSuccess(
          ctx: makeCtx(
            batchId: batchId,
            operation: "generate_timeline",
            model: model,
            startedAt: callStart,
            attempt: attempt
          ),
          finishedAt: turn.finishedAt,
          stdout: turn.text,
          stderr: turn.stderr,
          usage: accumulatedUsage
        )
        let llmCall = makeLLMCall(
          start: callStart,
          end: turn.finishedAt,
          input: currentPrompt,
          output: turn.text
        )
        return (cards, observations, nil, llmCall)
      }

      throw NSError(
        domain: "AntigravityProvider",
        code: -95,
        userInfo: [NSLocalizedDescriptionKey: "No timeline cards returned."]
      )
    } catch {
      logFailure(
        ctx: makeCtx(
          batchId: batchId,
          operation: "generate_timeline",
          model: model,
          startedAt: callStart,
          attempt: attempt
        ),
        finishedAt: lastTurn?.finishedAt ?? Date(),
        error: error,
        stdout: lastTurn?.text,
        stderr: lastTurn?.stderr,
        shellCommand: lastTurn?.shellCommand,
        usage: accumulatedUsage
      )
      throw error
    }
  }

  // MARK: - Two-step Fallback (Transcription + Activity Cards)

  func transcribeScreenshots(
    _ screenshots: [Screenshot],
    batchStartTime: Date,
    batchId: Int64?
  ) async throws -> (observations: [Observation], log: LLMCall) {
    guard !screenshots.isEmpty else {
      throw NSError(
        domain: "AntigravityProvider",
        code: -96,
        userInfo: [NSLocalizedDescriptionKey: "No screenshots to transcribe"]
      )
    }

    let callStart = Date()
    let model = resolvedModelId
    var lastTurn: AntigravityACPTurnResult?

    do {
      let frames = try await OneStepTimelineFrames.write(
        screenshots,
        maxHeight: 720,
        directoryPrefix: "Dayflow-antigravity-transcribe"
      )
      defer { frames.cleanup() }

      let inlineImages = timelineInlineImages(frames: frames)
      let prompt = """
        Transcribe the attached screenshots covering \(formatTimestampForPrompt(frames.windowStart)) to \(formatTimestampForPrompt(frames.windowEnd)).
        Return ONLY valid JSON:
        {"segments":[{"start":"MM:SS","end":"MM:SS","text":"factual description of what the user did"}]}
        Use offsets from 00:00 (window start) to \(formatSeconds(TimeInterval(max(1, frames.windowEnd - frames.windowStart)))).
        Do not use any tools.
        """

      let turn = try await runOnUtilityQueue {
        let session = try AntigravityACPSession.start(
          modelId: model,
          systemPromptAppend: Self.transcriptionSystemPrompt,
          cleanupSessionOnClose: true
        )
        defer { session.close() }
        return try session.prompt(prompt, images: inlineImages)
      }
      lastTurn = turn

      let observations = try parseObservations(
        from: turn.text,
        windowStart: frames.windowStart,
        windowEnd: frames.windowEnd,
        batchId: batchId,
        model: model
      )
      logSuccess(
        ctx: makeCtx(
          batchId: batchId,
          operation: "transcribe",
          model: model,
          startedAt: callStart
        ),
        finishedAt: turn.finishedAt,
        stdout: turn.text,
        stderr: turn.stderr,
        usage: turn.usage
      )
      let log = makeLLMCall(
        start: callStart,
        end: turn.finishedAt,
        input: prompt,
        output: turn.text
      )
      return (observations, log)
    } catch {
      logFailure(
        ctx: makeCtx(
          batchId: batchId,
          operation: "transcribe",
          model: model,
          startedAt: callStart
        ),
        finishedAt: lastTurn?.finishedAt ?? Date(),
        error: error,
        stdout: lastTurn?.text,
        stderr: lastTurn?.stderr,
        shellCommand: lastTurn?.shellCommand,
        usage: lastTurn?.usage
      )
      throw error
    }
  }

  func generateActivityCards(
    observations: [Observation],
    context: ActivityGenerationContext,
    batchId: Int64?
  ) async throws -> (cards: [ActivityCardData], log: LLMCall) {
    let callStart = Date()
    let model = resolvedModelId
    var lastTurn: AntigravityACPTurnResult?
    var accumulatedUsage: TokenUsage?
    var attempt = 1

    let prompt = buildActivityCardsPrompt(observations: observations, context: context)

    do {
      let session = try await runOnUtilityQueue {
        try AntigravityACPSession.start(
          modelId: model,
          systemPromptAppend: Self.cardGenerationSystemPrompt,
          cleanupSessionOnClose: true
        )
      }
      defer {
        Task.detached(priority: .utility) {
          session.close()
        }
      }

      var currentPrompt = prompt

      for currentAttempt in 1...Self.timelineMaxAttempts {
        attempt = currentAttempt
        let turnPrompt = currentPrompt
        let turn = try await runOnUtilityQueue {
          try session.prompt(turnPrompt)
        }
        lastTurn = turn
        accumulatedUsage = Self.combinedTokenUsage(accumulatedUsage, turn.usage)

        let parsed = try parseCards(from: turn.text)
        let normalized = ClaudeOutputValidator.snappingOuterEdges(
          normalizeCards(parsed, descriptors: context.categories),
          existingCards: context.existingCards,
          observations: observations
        )
        do {
          try ClaudeOutputValidator.validateActivityCards(
            normalized,
            existingCards: context.existingCards,
            observations: observations
          )
        } catch {
          guard currentAttempt < Self.timelineMaxAttempts else { throw error }
          currentPrompt =
            "The previous JSON failed validation: \(error.localizedDescription)\n"
            + "Return the FULL corrected JSON array only, with no code fences and no tool calls."
          continue
        }

        logSuccess(
          ctx: makeCtx(
            batchId: batchId,
            operation: "generate_cards",
            model: model,
            startedAt: callStart,
            attempt: attempt
          ),
          finishedAt: turn.finishedAt,
          stdout: turn.text,
          stderr: turn.stderr,
          usage: accumulatedUsage
        )
        let log = makeLLMCall(
          start: callStart,
          end: turn.finishedAt,
          input: currentPrompt,
          output: turn.text
        )
        return (normalized, log)
      }

      throw NSError(
        domain: "AntigravityProvider",
        code: -95,
        userInfo: [NSLocalizedDescriptionKey: "No activity cards returned."]
      )
    } catch {
      logFailure(
        ctx: makeCtx(
          batchId: batchId,
          operation: "generate_cards",
          model: model,
          startedAt: callStart,
          attempt: attempt
        ),
        finishedAt: lastTurn?.finishedAt ?? Date(),
        error: error,
        stdout: lastTurn?.text,
        stderr: lastTurn?.stderr,
        shellCommand: lastTurn?.shellCommand,
        usage: accumulatedUsage
      )
      throw error
    }
  }

  // MARK: - Prompt Construction & Validation

  private func buildTimelinePrompt(
    frames: OneStepTimelineFrames,
    previousCards: [ActivityCardData],
    categories: [LLMCategoryDescriptor],
    accessibilityLog: String?
  ) -> String {
    let userName = NSFullUserName()
      .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    let perMinute = frames.isOneFramePerMinute

    var prompt = ClaudeTimelinePrompt.template
      .replacingOccurrences(
        of: ClaudeTimelinePrompt.categoriesPlaceholder,
        with: categoriesSection(from: categories)
      )
      .replacingOccurrences(
        of: ClaudeTimelinePrompt.languagePlaceholder,
        with: LLMOutputLanguagePreferences.languageInstruction(forJSON: true) ?? ""
      )
    if userName.isEmpty {
      prompt = prompt.replacingOccurrences(
        of: ClaudeTimelinePrompt.nameGiven,
        with: ClaudeTimelinePrompt.nameMissing
      )
    }
    if !perMinute {
      prompt = prompt.replacingOccurrences(
        of: ClaudeTimelinePrompt.perMinuteFrames,
        with: ClaudeTimelinePrompt.irregularFrames
      )
    }

    let overrides = AntigravityPromptPreferences.load()
    var customSections: [String] = []
    if let title = overrides.titleBlock, !title.isEmpty {
      customSections.append("CUSTOM TITLE STYLE:\n" + title)
    }
    if let summary = overrides.summaryBlock, !summary.isEmpty {
      customSections.append("CUSTOM SUMMARY STYLE:\n" + summary)
    }
    if let detailed = overrides.detailedBlock, !detailed.isEmpty {
      customSections.append("CUSTOM DETAILED SUMMARY STYLE:\n" + detailed)
    }

    let previousCardsData = try? JSONEncoder().encode(previousCards)
    let previousCardsJSON = previousCardsData.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"

    var text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    if !customSections.isEmpty {
      text += "\n\n" + customSections.joined(separator: "\n\n")
    }
    text += "\n\nINPUTS:\n"
    if !userName.isEmpty {
      text += "User: " + userName + "\n"
    }
    text += "Previous cards: " + previousCardsJSON + "\n"
    text +=
      "New screenshots: " + String(frames.frames.count) + " frames, covering "
      + formatTimestampForPrompt(frames.windowStart) + " to "
      + formatTimestampForPrompt(frames.windowEnd)
      + ". Each is attached below, labeled with its time.\n\n"
    text += "Do not narrate or summarize individual frames before the answer.\n\n"
    text += ClaudeTimelinePrompt.outputBlock
    if let accessibilityLog {
      text += ClaudeTimelinePrompt.accessibilityLogSection(accessibilityLog)
    }
    return text
  }

  private func buildActivityCardsPrompt(
    observations: [Observation],
    context: ActivityGenerationContext
  ) -> String {
    let overrides = AntigravityPromptPreferences.load()
    let titleSection = overrides.titleBlock ?? ClaudePromptDefaults.titleBlock
    let summarySection = overrides.summaryBlock ?? ClaudePromptDefaults.summaryBlock
    let detailedSection = overrides.detailedBlock ?? ClaudePromptDefaults.detailedSummaryBlock

    let transcriptText = observations.map { obs in
      "[\(formatTimestampForPrompt(obs.startTs)) - \(formatTimestampForPrompt(obs.endTs))]: \(obs.observation)"
    }.joined(separator: "\n")

    let existingCardsData = try? JSONEncoder().encode(context.existingCards)
    let existingCardsJSON = existingCardsData.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    let languageInstruction = LLMOutputLanguagePreferences.languageInstruction(forJSON: true) ?? ""

    return """
      Turn the following timestamped activity observations into Dayflow timeline cards.
      \(categoriesSection(from: context.categories))

      \(titleSection)

      \(summarySection)

      \(detailedSection)

      \(languageInstruction)

      Previous cards:
      \(existingCardsJSON)

      Observations:
      \(transcriptText)

      \(ClaudeTimelinePrompt.outputBlock)
      Return ONLY the JSON array. Do not call any tools.
      """
  }

  private func timelineInlineImages(frames: OneStepTimelineFrames) -> [AntigravityInlineImage] {
    let labelFormatter = DateFormatter()
    labelFormatter.dateFormat = frames.isOneFramePerMinute ? "h:mm a" : "h:mm:ss a"
    labelFormatter.locale = Locale(identifier: "en_US_POSIX")
    labelFormatter.timeZone = TimeZone.current
    return frames.frames.map { frame in
      let label = labelFormatter.string(
        from: Date(timeIntervalSince1970: TimeInterval(frame.capturedAt))
      )
      return AntigravityInlineImage(
        label: "Frame at " + label,
        path: frame.url.path,
        mimeType: "image/jpeg"
      )
    }
  }

  private func buildTimelineCorrectionPrompt(
    validationError: String,
    windowStart: String,
    windowEnd: String
  ) -> String {
    """
    The previous JSON output has validation errors. Fix it using the screenshots and context already in this conversation.

    Issues:
    \(validationError)

    Requirements:
    - Return the FULL corrected JSON array, not a diff.
    - The cards together must cover the previous cards' time and the new window, \(windowStart) to \(windowEnd), with no gaps and no overlaps, and must not extend past \(windowEnd).
    - Every card except the last must be 10 to 60 minutes long. Fold a shorter stretch into the neighbouring card and keep its detail lines.
    - Keep the detailedSummary lines that were correct; only change what the issues require.
    - Do not use tools. Output JSON only, with no code fences or extra text.
    """
  }

  private func validatedTimelineCards(
    from output: String,
    previousCards: [ActivityCardData],
    window: Observation,
    categories: [LLMCategoryDescriptor],
    batchId: Int64?,
    model: String,
    attempt: Int
  ) throws -> [ActivityCardData] {
    let parsedCards = try parseCards(from: output)
    let normalizedCards = ClaudeOutputValidator.snappingOuterEdges(
      normalizeCards(parsedCards, descriptors: categories),
      existingCards: previousCards,
      observations: [window]
    )
    do {
      try ClaudeOutputValidator.validateActivityCards(
        normalizedCards,
        existingCards: previousCards,
        observations: [window]
      )
    } catch {
      let detail = error.localizedDescription
      AnalyticsService.shared.captureValidationFailure(
        provider: "antigravity_acp",
        providerID: providerID,
        operation: "generate_timeline",
        validationType: "time_coverage",
        attempt: attempt,
        model: model,
        batchId: batchId,
        errorDetail: detail
      )
      throw NSError(
        domain: "AntigravityProvider",
        code: -93,
        userInfo: [NSLocalizedDescriptionKey: detail]
      )
    }
    return normalizedCards
  }

  private func parseObservations(
    from output: String,
    windowStart: Int,
    windowEnd: Int,
    batchId: Int64?,
    model: String
  ) throws -> [Observation] {
    struct Segment: Decodable {
      let start: String
      let end: String
      let text: String
    }
    struct Envelope: Decodable {
      let segments: [Segment]
    }

    let cleaned = stripMarkdownCodeFences(output.trimmingCharacters(in: .whitespacesAndNewlines))
    let candidate: String
    if let startIdx = cleaned.firstIndex(of: "{"), let endIdx = cleaned.lastIndex(of: "}"),
      startIdx <= endIdx
    {
      candidate = String(cleaned[startIdx...endIdx])
    } else {
      candidate = cleaned
    }

    guard let data = candidate.data(using: .utf8),
      let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
      !envelope.segments.isEmpty
    else {
      // Fallback: treat the plain summary text as one observation covering the window.
      guard !cleaned.isEmpty else {
        throw NSError(
          domain: "AntigravityProvider",
          code: -32,
          userInfo: [NSLocalizedDescriptionKey: "Empty transcription returned by Antigravity."]
        )
      }
      return [
        Observation(
          id: nil,
          batchId: batchId ?? -1,
          startTs: windowStart,
          endTs: windowEnd,
          observation: cleaned,
          metadata: nil,
          llmModel: model,
          createdAt: Date()
        )
      ]
    }

    let duration = max(1, windowEnd - windowStart)
    return envelope.segments.compactMap { seg in
      let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      let startOffset = min(duration, max(0, parseVideoTimestamp(seg.start)))
      let endOffset = min(duration, max(startOffset + 1, parseVideoTimestamp(seg.end)))
      return Observation(
        id: nil,
        batchId: batchId ?? -1,
        startTs: windowStart + startOffset,
        endTs: min(windowEnd, windowStart + endOffset),
        observation: text,
        metadata: nil,
        llmModel: model,
        createdAt: Date()
      )
    }
  }
}
