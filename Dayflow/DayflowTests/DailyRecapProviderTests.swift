import SwiftUI
import XCTest

@testable import Dayflow

final class DailyRecapProviderTests: XCTestCase {
  private final class ResponsesProtocol: URLProtocol {
    static var receivedRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool {
      request.url?.host == "recap-tests.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      Self.receivedRequest = request
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(
        self,
        didLoad: Data(
          #"{"output":[{"type":"message","content":[{"type":"output_text","text":"Synthetic recap"}]}]}"#
            .utf8))
      client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
  }

  private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let suite = "DailyRecapProviderTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults)
  }

  func testProviderSelectionsRoundTripWithoutChangingMainRouting() throws {
    try withDefaults { defaults in
      try LLMProviderRoutingStore.save(LLMProviderRouting(primary: .gemini), to: defaults)
      for provider in DailyRecapProvider.allCases {
        provider.save(to: defaults)
        XCTAssertEqual(DailyRecapProvider.load(from: defaults), provider)
        XCTAssertEqual(try LLMProviderRoutingStore.load(from: defaults).primary, .gemini)
      }
      XCTAssertEqual(Set(DailyRecapProvider.allCases).count, 8)
    }
  }

  func testInitialSelectionAndExistingRawValuesAreNotMigratedToNewProviders() throws {
    try withDefaults { defaults in
      for primary: LLMProviderID in [.copilot, .openAICompatible] {
        defaults.removeObject(forKey: "dailyRecapProvider_v1")
        try LLMProviderRoutingStore.save(LLMProviderRouting(primary: primary), to: defaults)
        XCTAssertEqual(DailyRecapProvider.load(from: defaults), .none)
      }
      for rawValue in ["dayflow", "claude", "chatgpt", "gemini", "local", "none"] {
        defaults.set(rawValue, forKey: "dailyRecapProvider_v1")
        XCTAssertEqual(DailyRecapProvider.load(from: defaults).rawValue, rawValue)
      }
    }
  }

  func testAvailabilityUsesSettingsModelAndDoesNotRequireCredentialForKeylessEndpoints() throws {
    try withDefaults { defaults in
      var snapshot = DailyRecapGenerator.configuredProviderAvailability(
        from: defaults, copilotInstalled: false)
      XCTAssertEqual(snapshot[.copilot]?.isAvailable, false)
      XCTAssertEqual(snapshot[.custom]?.isAvailable, false)

      XCTAssertTrue(CopilotPreferences.save(modelID: "settings-copilot-model", to: defaults))
      XCTAssertTrue(
        OpenAICompatiblePreferences.save(
          .init(preset: .custom, baseURL: "https://example.invalid/v1", modelID: "settings-model"),
          to: defaults))
      snapshot = DailyRecapGenerator.configuredProviderAvailability(
        from: defaults, copilotInstalled: true)
      XCTAssertEqual(snapshot[.copilot]?.isAvailable, true)
      XCTAssertEqual(snapshot[.copilot]?.detail, "settings-copilot-model")
      XCTAssertEqual(snapshot[.custom]?.isAvailable, true)
      XCTAssertEqual(snapshot[.custom]?.detail, "settings-model")

      defaults.set("--invalid", forKey: CopilotPreferences.modelKey)
      XCTAssertTrue(
        OpenAICompatiblePreferences.save(
          .init(preset: .custom, baseURL: "", modelID: ""), to: defaults))
      snapshot = DailyRecapGenerator.configuredProviderAvailability(
        from: defaults, copilotInstalled: true)
      XCTAssertEqual(snapshot[.copilot]?.isAvailable, false)
      XCTAssertEqual(snapshot[.custom]?.isAvailable, false)
    }
  }

  func testCustomRuntimeReusesSettingsAndKeychainNamespaceForBothAPIStyles() throws {
    try withDefaults { defaults in
      for style: OpenAICompatibleAPIStyle in [.chatCompletions, .responses] {
        let configuration = OpenAICompatibleConfiguration(
          preset: .custom, baseURL: "https://example.invalid/api/v1",
          modelID: "settings-model", omitTemperature: true, apiStyle: style)
        XCTAssertTrue(OpenAICompatiblePreferences.save(configuration, to: defaults))
        var credentialLookups: [String] = []
        let runtime = try XCTUnwrap(
          OpenAICompatiblePreferences.runtimeConfiguration(
            from: defaults,
            retrieveCredential: {
              credentialLookups.append($0)
              return " test-only-credential "
            }))
        XCTAssertEqual(credentialLookups, [OpenAICompatiblePreferences.keychainProvider])
        XCTAssertEqual(runtime.endpoint, configuration.baseURL)
        XCTAssertEqual(runtime.modelID, configuration.modelID)
        XCTAssertEqual(runtime.apiStyle, style)
        XCTAssertTrue(runtime.omitTemperature)
        XCTAssertEqual(runtime.bearerToken, "test-only-credential")
      }
      OpenAICompatiblePreferences.reset(in: defaults)
      XCTAssertNil(
        OpenAICompatiblePreferences.runtimeConfiguration(
          from: defaults,
          retrieveCredential: { _ in
            XCTFail("An incomplete configuration must not look up a credential")
            return nil
          }))
    }
  }

  func testBothNewRoutesGenerateAndParseRecapsWithoutUsingMainProvider() async throws {
    for selected: DailyRecapProvider in [.copilot, .custom] {
      var routed: [DailyRecapProvider] = []
      let generator = DailyRecapGenerator { provider in
        routed.append(provider)
        return OpenAICompatibleProvider(
          configuration: .init(
            configuration: .init(
              preset: .custom, baseURL: "https://example.invalid/v1", modelID: "settings-model"),
            bearerToken: nil)
        ) { request, operation, _ in
          XCTAssertEqual(request.model, "settings-model")
          XCTAssertEqual(operation, "generate_text")
          let prompt = try XCTUnwrap(request.messages.first?.content.first?.text)
          XCTAssertTrue(prompt.contains("Updated the release checklist."))
          XCTAssertTrue(prompt.contains(#""done""#))
          return #"{"done":["Updated the release checklist."],"next":"Review the checklist."}"#
        }
      }
      let draft = try await generator.generate(context: context(), provider: selected)
      XCTAssertEqual(routed, [selected])
      XCTAssertEqual(draft.highlights.map(\.text), ["Updated the release checklist."])
      XCTAssertEqual(draft.tasks.map(\.text), ["Review the checklist."])
      XCTAssertEqual(draft.generation?.provider, selected)
      XCTAssertEqual(draft.generation?.modelOrTool, "settings-model")
      XCTAssertEqual(draft.generation?.sourceDay, "2026-12-10")
      XCTAssertTrue(draft.generation?.displayLabel.contains(selected.displayName) == true)
    }
  }

  func testConfiguredRoutePropagatesErrorsAndRejectsMalformedRecaps() async throws {
    for selected: DailyRecapProvider in [.copilot, .custom] {
      let failing = DailyRecapGenerator { _ in throw URLError(.userAuthenticationRequired) }
      do {
        _ = try await failing.generate(context: context(), provider: selected)
        XCTFail("Provider errors must not fall back to another provider")
      } catch {
        XCTAssertEqual((error as? URLError)?.code, .userAuthenticationRequired)
      }
      let malformed = DailyRecapGenerator { _ in
        OpenAICompatibleProvider(
          configuration: .init(
            configuration: .init(
              preset: .custom, baseURL: "https://example.invalid/v1", modelID: "test"),
            bearerToken: nil)
        ) { _, _, _ in "not JSON" }
      }
      do {
        _ = try await malformed.generate(context: context(), provider: selected)
        XCTFail("Malformed recaps must not be accepted")
      } catch DailyRecapGeneratorError.invalidJSONResponse {
      }
    }
  }

  func testResponsesTextGenerationUsesSavedAPIStyleWithoutNetwork() async throws {
    let suite = "DailyRecapResponsesTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    XCTAssertTrue(URLProtocol.registerClass(ResponsesProtocol.self))
    defer {
      URLProtocol.unregisterClass(ResponsesProtocol.self)
      ResponsesProtocol.receivedRequest = nil
    }
    XCTAssertTrue(
      OpenAICompatiblePreferences.save(
        .init(
          preset: .custom, baseURL: "https://recap-tests.invalid/v1", modelID: "responses-model",
          omitTemperature: true, apiStyle: .responses),
        to: defaults))
    let provider = try DailyRecapGenerator.makeConfiguredProvider(
      .custom, from: defaults,
      retrieveCredential: {
        XCTAssertEqual($0, OpenAICompatiblePreferences.keychainProvider)
        return "test-only-credential"
      })
    let (text, _) = try await provider.generateText(prompt: "Synthetic fixture only")
    XCTAssertEqual(text, "Synthetic recap")
    let request = try XCTUnwrap(ResponsesProtocol.receivedRequest)
    XCTAssertEqual(request.url?.absoluteString, "https://recap-tests.invalid/v1/responses")
    XCTAssertEqual(
      request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only-credential")
    let data: Data
    if let body = request.httpBody {
      data = body
    } else {
      let stream = try XCTUnwrap(request.httpBodyStream)
      stream.open()
      defer { stream.close() }
      var buffer = [UInt8](repeating: 0, count: 4096)
      var body = Data()
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        guard count > 0 else { break }
        body.append(buffer, count: count)
      }
      data = body
    }
    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(body["model"] as? String, "responses-model")
    let input = try XCTUnwrap(body["input"] as? [[String: Any]])
    XCTAssertEqual(input.count, 1)
    XCTAssertEqual(input.first?["role"] as? String, "user")
    XCTAssertNil(body["messages"])
    XCTAssertNil(body["temperature"])
  }

  @MainActor
  func testProviderOnboardingRendersEightOptionsInCompactWindow() throws {
    let availability = Dictionary(
      uniqueKeysWithValues: DailyRecapProvider.allCases.map {
        ($0, DailyRecapProviderAvailability(isAvailable: true, detail: $0.displayName))
      })
    let view = NSHostingView(
      rootView: DailyProviderOnboardingView(
        selectedProvider: .copilot, providerAvailability: availability,
        isRefreshingProviderAvailability: false, canContinue: true,
        onSelectProvider: { _ in }, onContinue: {}
      ).frame(width: 500, height: 760))
    view.frame = NSRect(x: 0, y: 0, width: 500, height: 760)
    view.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let image = NSImage(size: view.bounds.size)
    image.addRepresentation(bitmap)
    let attachment = XCTAttachment(image: image)
    attachment.name = "Daily provider onboarding - compact window"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertLessThanOrEqual(view.fittingSize.height, 760)
  }

  private func context() -> DailyRecapGenerationContext {
    DailyRecapGenerationContext(
      targetDayString: "2026-12-11", sourceDayString: "2026-12-10",
      cards: [
        TimelineCard(
          recordId: nil, batchId: nil, startTimestamp: "9:00 AM", endTimestamp: "10:00 AM",
          category: "Work", subcategory: "", title: "Updated the release checklist.",
          summary: "Updated the release checklist.", detailedSummary: "", day: "2026-12-10",
          distractions: nil, videoSummaryURL: nil, otherVideoSummaryURLs: nil, appSites: nil)
      ],
      observations: [], priorEntries: [], highlightsTitle: "Highlights",
      tasksTitle: "Next", blockersTitle: "Blockers")
  }
}
