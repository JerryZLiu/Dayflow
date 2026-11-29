import XCTest

@testable import Dayflow

/// The Daily brief's `claude -p` runs: which model they use and which tools they get.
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

  /// Without ToolSearch, Claude Code puts every connector tool's full definition in every
  /// request, which made a brief cost about $13 for a user with many connectors.
  func testEveryPartCanUseToolSearch() throws {
    for part in DailyBriefGenerator.Part.allCases {
      let options = try options(part)
      let tools = options.tools.split(separator: ",").map(String.init)
      XCTAssertTrue(tools.contains("ToolSearch"), "\(part) run is missing ToolSearch in --tools")
      XCTAssertTrue(
        options.allowedTools.contains("ToolSearch"),
        "\(part) run is missing ToolSearch in --allowedTools")
    }
  }

  /// Tool search must not change what the runs could already do.
  func testEveryPartKeepsItsOtherTools() throws {
    for part in DailyBriefGenerator.Part.allCases {
      let options = try options(part)
      let tools = Set(options.tools.split(separator: ",").map(String.init))
      XCTAssertEqual(tools, ["Read", "WebSearch", "WebFetch", "ToolSearch"], "\(part)")
      XCTAssertTrue(options.loadsUserMCPServers, "\(part) run should load the user's connectors")
    }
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
