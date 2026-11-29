import XCTest

@testable import Dayflow

/// The Daily brief's runs: models, tools, reading anti-repetition, and the Codex and Gemini paths.
final class DailyBriefCommandOptionsTests: XCTestCase {
  private var runDirectory: URL!

  override func setUpWithError() throws {
    runDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DailyBriefCommandOptionsTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: runDirectory)
  }

  private func options(_ part: DailyBriefGenerator.Part) throws
    -> ClaudeCLIStructuredOutputOptions
  {
    try DailyBriefGenerator.commandOptions(
      part: part, runDirectory: runDirectory,
      candidatesDirectory: runDirectory.appendingPathComponent("candidates"))
  }

  func testModelSplitUsesOpusForDocketAndHaikuForExtras() {
    XCTAssertEqual(DailyBriefGenerator.Part.docket.model, "opus")
    XCTAssertEqual(DailyBriefGenerator.Part.extras.model, "haiku")
  }

  /// Docket keeps ToolSearch + Read + user connectors so it can inspect Slack/email/transcripts.
  func testDocketKeepsConnectorsAndToolSearch() throws {
    let opts = try options(.docket)
    let tools = Set(opts.tools.split(separator: ",").map(String.init))
    XCTAssertEqual(tools, ["Read", "WebSearch", "WebFetch", "ToolSearch"])
    XCTAssertTrue(opts.allowedTools.contains("ToolSearch"))
    XCTAssertTrue(opts.loadsUserMCPServers)
    XCTAssertNil(opts.settingSources)
  }

  /// Extras (reading, news, completed) gets everything the docket run has: Read on agent
  /// transcripts, the web, tool search, Dayflow's read-only tools, and the user's connectors.
  func testExtrasGetsTheSameToolsAsDocket() throws {
    let docket = try options(.docket)
    let extras = try options(.extras)
    XCTAssertEqual(
      Set(extras.tools.split(separator: ",").map(String.init)),
      Set(docket.tools.split(separator: ",").map(String.init)))
    XCTAssertEqual(Set(extras.allowedTools), Set(docket.allowedTools))
    XCTAssertTrue(extras.loadsUserMCPServers)
    XCTAssertEqual(extras.mcpConfigPath == nil, docket.mcpConfigPath == nil)
    XCTAssertNil(extras.settingSources)
  }

  /// The period summary passes `--setting-sources ""` so the user's Claude settings,
  /// plugins and hooks don't load; older Claude CLIs drop the flag instead of failing.
  func testSettingSourcesFlagIsPassedAndDroppedOnOldCLIs() throws {
    let opts = ClaudeCLIStructuredOutputOptions(
      tools: "", jsonSchema: "{}", name: "dayflow-daily-brief-summary", settingSources: "")
    let runner = ChatCLIProcessRunner()
    let parts = runner.buildClaudeCommandParts(
      prompt: "ignored",
      imagePaths: [],
      model: DailyBriefGenerator.model,
      disableTools: false,
      profile: .structuredOutput(opts)
    )
    let flagIndex = try XCTUnwrap(parts.firstIndex(of: "--setting-sources"))
    XCTAssertEqual(parts[flagIndex + 1], LoginShellRunner.shellEscape(""))

    // Older Claude CLIs without --setting-sources drop the flag cleanly.
    let stripped = ChatCLIProcessRunner.removingUnsupportedClaudeFlags(
      parts, helpText: "  --tools <tools...>  Specify tools\n")
    XCTAssertFalse(stripped.contains("--setting-sources"))
  }

  func testReadingCooldownLedgerTracksTopicsDomainsAndWindow() {
    let oldBrief = makeBrief(
      day: "2026-10-15",
      reading: [
        DailyBriefReadingItem(
          title: "Too old", url: "https://old.example.com/post", topicSlug: "ancient-topic")
      ]
    )
    let tenDaysAgo = makeBrief(
      day: "2026-11-19",
      reading: [
        DailyBriefReadingItem(
          title: "Mid window", url: "https://mid.example.com/a", topicSlug: "ai-sycophancy")
      ]
    )
    let twoDaysAgo = makeBrief(
      day: "2026-11-27",
      reading: [
        DailyBriefReadingItem(
          title: "Recent blog", url: "https://www.emilkowal.ski/ui/great-animations",
          topicSlug: "ui-animation-timing"),
        DailyBriefReadingItem(
          title: "GitHub repo", url: "https://github.com/user/repo", topicSlug: "caret-position"),
      ],
      news: [
        DailyBriefNewsItem(
          headline: "News item", url: "https://news.example.com/1", topicSlug: "chip-controls")
      ]
    )

    let ledger = DailyBriefGenerator.readingCooldownLedger(
      from: [oldBrief, tenDaysAgo, twoDaysAgo], today: "2026-11-29")

    XCTAssertFalse(ledger.contains("Too old"))
    XCTAssertFalse(ledger.contains("ancient-topic"))
    XCTAssertTrue(ledger.contains("ai-sycophancy"))
    XCTAssertTrue(ledger.contains("ui-animation-timing"))
    XCTAssertTrue(ledger.contains("chip-controls"))
    // Domain cooldown covers last 7 days only, excluding multi-author platforms like github.com.
    XCTAssertTrue(ledger.contains("emilkowal.ski"))
    XCTAssertTrue(ledger.contains("news.example.com"))
    let domainLine =
      ledger.split(separator: "\n").first { $0.contains("Cooled-down domains") }.map(String.init)
      ?? ""
    XCTAssertFalse(domainLine.contains("mid.example.com"))
    XCTAssertFalse(domainLine.contains("github.com"))
  }

  func testDeduplicateReadingAndNewsDropsPriorURLsAndSameDayDupes() {
    let prior = makeBrief(
      day: "2026-11-20",
      reading: [
        DailyBriefReadingItem(
          title: "Seen before", url: "https://www.emilkowal.ski/ui/great-animations/")
      ]
    )
    let incomingReading = [
      // Same URL with tracking query params -> dropped by 60-day canonical dedupe.
      DailyBriefReadingItem(
        title: "Repeat", url: "https://emilkowal.ski/ui/great-animations?utm_source=hn&ref=foo",
        topicSlug: "ui-motion"),
      DailyBriefReadingItem(
        title: "Fresh 1", url: "https://example.com/a", topicSlug: "proactive-ai"),
      // Same topicSlug within same day -> dropped.
      DailyBriefReadingItem(
        title: "Same topic", url: "https://other.org/b", topicSlug: "proactive-ai"),
      // Same non-multi-author domain within same day -> dropped.
      DailyBriefReadingItem(
        title: "Same domain", url: "https://example.com/c", topicSlug: "other-topic"),
      // Multi-author domain (youtube.com) with distinct ?v= and topic -> both kept.
      DailyBriefReadingItem(
        title: "YT 1", url: "https://www.youtube.com/watch?v=AAA", topicSlug: "state-machines"),
      DailyBriefReadingItem(
        title: "YT 2", url: "https://www.youtube.com/watch?v=BBB", topicSlug: "poker-cfr"),
    ]
    let incomingNews = [
      DailyBriefNewsItem(
        headline: "Collides with reading topic", url: "https://news.org/1",
        topicSlug: "proactive-ai"),
      DailyBriefNewsItem(
        headline: "Fresh news", url: "https://news.org/2", topicSlug: "gpu-debt"),
    ]

    let (reading, news) = DailyBriefGenerator.deduplicateReadingAndNews(
      reading: incomingReading, news: incomingNews, recentBriefs: [prior], today: "2026-11-29")

    XCTAssertEqual(reading.map(\.title), ["Fresh 1", "YT 1", "YT 2"])
    XCTAssertEqual(news.map(\.headline), ["Fresh news"])
  }

  func testProviderPartsAndEligibilityMapping() {
    XCTAssertEqual(DailyBriefGenerator.Provider(llmProvider: .claude), .claude)
    XCTAssertEqual(DailyBriefGenerator.Provider(llmProvider: .chatGPT), .chatGPT)
    XCTAssertEqual(DailyBriefGenerator.Provider(llmProvider: .gemini), .gemini)
    XCTAssertNil(DailyBriefGenerator.Provider(llmProvider: .local))
    XCTAssertNil(DailyBriefGenerator.Provider(llmProvider: .dayflow))

    XCTAssertEqual(DailyBriefGenerator.Provider.claude.parts, [.docket, .extras])
    XCTAssertTrue(DailyBriefGenerator.Provider.claude.includesDocket)
    XCTAssertEqual(DailyBriefGenerator.Provider.chatGPT.parts, [.extras])
    XCTAssertFalse(DailyBriefGenerator.Provider.chatGPT.includesDocket)
    XCTAssertEqual(DailyBriefGenerator.Provider.gemini.parts, [.extras])
    XCTAssertFalse(DailyBriefGenerator.Provider.gemini.includesDocket)
  }

  func testBuildCodexCommandPartsForDailyBriefVsDefault() {
    // Default Codex run keeps web_search=disabled and no sandbox/schema flags.
    let defaultParts = ChatCLIProcessRunner.buildCodexCommandParts(
      executableCommand: "codex",
      prompt: "hello",
      model: "gpt-6-luna"
    )
    XCTAssertTrue(defaultParts.contains("web_search=disabled"))
    XCTAssertFalse(defaultParts.contains("--output-schema"))
    XCTAssertFalse(defaultParts.contains("--ignore-rules"))
    XCTAssertFalse(defaultParts.contains("-s"))

    // Daily Brief Codex run enables live web search, read-only sandbox, strict schema, and ignores rules.
    let briefOptions = CodexCLIExecutionOptions(
      webSearch: "live",
      sandbox: "read-only",
      outputSchemaPath: "/tmp/schema.json",
      ignoreRules: true
    )
    let briefParts = ChatCLIProcessRunner.buildCodexCommandParts(
      executableCommand: "codex",
      prompt: "brief prompt",
      model: DailyBriefGenerator.codexExtrasModel,
      reasoningEffort: DailyBriefGenerator.codexExtrasReasoningEffort,
      configOverrides: DailyBriefGenerator.codexExtrasConfigOverrides,
      options: briefOptions
    )
    XCTAssertTrue(briefParts.contains("--ephemeral"))
    XCTAssertTrue(briefParts.contains("--ignore-user-config"))
    XCTAssertTrue(briefParts.contains("--ignore-rules"))
    XCTAssertTrue(briefParts.contains("web_search=live"))
    XCTAssertFalse(briefParts.contains("web_search=disabled"))
    XCTAssertTrue(briefParts.contains("-s"))
    XCTAssertTrue(briefParts.contains("read-only"))
    XCTAssertTrue(briefParts.contains("--output-schema"))
  }

  func testStrictOpenAISchemaCoversAllPropertiesAndDecodesNullOptionals() throws {
    let extrasSchema = DailyBriefGenerator.schema(for: .extras)
    let strict = DailyBriefGenerator.strictOpenAISchema(extrasSchema)

    func assertAllObjectsStrict(_ node: [String: Any], path: String) {
      if (node["type"] as? String) == "object"
        || (node["type"] as? [String])?.contains("object") == true,
        let props = node["properties"] as? [String: [String: Any]]
      {
        let required = Set(node["required"] as? [String] ?? [])
        XCTAssertEqual(required, Set(props.keys), "Missing required keys at \(path)")
        XCTAssertEqual(
          node["additionalProperties"] as? Bool, false, "additionalProperties at \(path)")
        for (key, child) in props {
          assertAllObjectsStrict(child, path: "\(path).\(key)")
        }
      } else if let items = node["items"] as? [String: Any] {
        assertAllObjectsStrict(items, path: "\(path)[]")
      }
    }

    assertAllObjectsStrict(strict, path: "root")

    // Verify optional properties (e.g. related_reading, imageUrl) accept null and decode to nil.
    let props = try XCTUnwrap(strict["properties"] as? [String: [String: Any]])
    let readingProp = try XCTUnwrap(props["related_reading"])
    XCTAssertEqual(readingProp["type"] as? [String], ["array", "null"])

    let sampleJSON = """
      {
        "notes": "checked",
        "order": ["related_reading"],
        "completed_yesterday": null,
        "industry_news": null,
        "related_reading": [{
          "title": "Agents with Taste",
          "source": "emilkowal.ski",
          "url": "https://emilkowal.ski/ui/agents-with-taste",
          "reason": "You were tuning Spring composer motion yesterday.",
          "imageUrl": null,
          "hook": "Emil Kowalski encodes UI taste into agent skills",
          "minutes": 6,
          "topicSlug": "agent-ui-taste",
          "angle": "skill files for UI polish",
          "why": "verified live"
        }]
      }
      """
    let decoded = try JSONDecoder().decode(DailyBriefContent.self, from: Data(sampleJSON.utf8))
    XCTAssertNil(decoded.completedYesterday)
    XCTAssertNil(decoded.industryNews)
    XCTAssertEqual(decoded.relatedReading?.count, 1)
    XCTAssertNil(decoded.relatedReading?.first?.imageUrl)
    XCTAssertEqual(decoded.relatedReading?.first?.topicSlug, "agent-ui-taste")
  }

  func testAdaptedExtrasPromptMatchesProvider() {
    let base =
      "For the web you have **WebSearch** and **WebFetch**. Open every link you plan to include with WebFetch."
    XCTAssertEqual(DailyBriefGenerator.adaptedExtrasPrompt(base, for: .claude), base)

    let codexPrompt = DailyBriefGenerator.adaptedExtrasPrompt(base, for: .chatGPT)
    XCTAssertFalse(codexPrompt.contains("WebFetch"))
    XCTAssertTrue(codexPrompt.contains("opening the page"))

    let geminiPrompt = DailyBriefGenerator.adaptedExtrasPrompt(base, for: .gemini)
    XCTAssertFalse(geminiPrompt.contains("WebFetch"))
    XCTAssertTrue(geminiPrompt.contains("Google Search"))
    XCTAssertTrue(geminiPrompt.contains("vertexaisearch"))
  }

  func testWebURLRejectsSearchRedirectLinks() {
    XCTAssertEqual(
      DailyBriefGenerator.webURL("https://emilkowal.ski/ui/agents-with-taste"),
      "https://emilkowal.ski/ui/agents-with-taste"
    )
    XCTAssertNil(
      DailyBriefGenerator.webURL(
        "https://vertexaisearch.cloud.google.com/grounding-api-redirect/AUZIYQ123"))
    XCTAssertNil(DailyBriefGenerator.webURL("https://www.google.com/url?q=https://example.com"))
    XCTAssertNil(DailyBriefGenerator.webURL("javascript:alert(1)"))
  }

  func testParseCodexAndGeminiStatsAndThoughtFiltering() {
    let codexJSONL = """
      {"type":"item.completed","item":{"type":"web_search","action":{"type":"search"},"query":"test"}}
      {"type":"item.completed","item":{"type":"web_search","action":{"type":"open_page","url":"https://example.com"}}}
      {"type":"turn.completed","usage":{"input_tokens":10000,"cached_input_tokens":6000,"output_tokens":1000}}
      """
    let codexStats = DailyBriefGenerator.parseCodexStats(
      rawStdout: codexJSONL, model: "gpt-6.2-sol", apiSeconds: 28.5)
    XCTAssertEqual(codexStats.provider, "chatgpt")
    XCTAssertEqual(codexStats.model, "gpt-6.2-sol")
    XCTAssertEqual(codexStats.inputTokens, 4000)
    XCTAssertEqual(codexStats.cacheReadTokens, 6000)
    XCTAssertEqual(codexStats.outputTokens, 1000)
    XCTAssertEqual(codexStats.toolCalls?["WebSearch"], 1)
    XCTAssertEqual(codexStats.toolCalls?["OpenPage"], 1)
    XCTAssertNotNil(codexStats.costUSD)

    let geminiResponse: [String: Any] = [
      "modelVersion": "gemini-4-hydrogen",
      "usageMetadata": [
        "promptTokenCount": 6000,
        "cachedContentTokenCount": 0,
        "candidatesTokenCount": 1200,
        "thoughtsTokenCount": 4800,
      ],
      "candidates": [
        [
          "content": [
            "parts": [
              ["thought": true, "text": "internal thinking {"],
              ["text": "{\"order\":[]}"],
            ]
          ],
          "groundingMetadata": ["webSearchQueries": ["query 1", "query 2"]],
          "urlContextMetadata": ["urlMetadata": [["retrievedUrl": "https://example.com"]]],
        ]
      ],
    ]
    XCTAssertEqual(
      DailyBriefGenerator.extractGeminiAnswerText(from: geminiResponse), "{\"order\":[]}")
    let geminiStats = DailyBriefGenerator.parseGeminiStats(
      responseJSON: geminiResponse, model: "gemini-4-hydrogen", apiSeconds: 55.0)
    XCTAssertEqual(geminiStats.provider, "gemini")
    XCTAssertEqual(geminiStats.inputTokens, 6000)
    XCTAssertEqual(geminiStats.outputTokens, 6000)
    XCTAssertEqual(geminiStats.toolCalls?["GoogleSearch"], 2)
    XCTAssertEqual(geminiStats.toolCalls?["URLContext"], 1)
    XCTAssertEqual(geminiStats.costUSD ?? 0, 0.054, accuracy: 0.0001)
  }

  private func makeBrief(
    day: String,
    reading: [DailyBriefReadingItem] = [],
    news: [DailyBriefNewsItem] = []
  ) -> DailyBrief {
    var content = DailyBriefContent(order: [])
    if !reading.isEmpty {
      content.relatedReading = reading
      content.order.append("related_reading")
    }
    if !news.isEmpty {
      content.industryNews = news
      content.order.append("industry_news")
    }
    return DailyBrief(day: day, sourceDay: day, generatedAt: Date(), content: content)
  }
}
