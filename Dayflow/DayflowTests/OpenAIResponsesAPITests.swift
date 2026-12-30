import XCTest

@testable import Dayflow

final class OpenAIResponsesAPITests: XCTestCase {
  func testResponsesURLFollowsTheChatCompletionsBase() {
    let cases = [
      "https://example.com/v1": "https://example.com/v1/responses",
      "https://example.com/api/v1/": "https://example.com/api/v1/responses",
      "https://example.com/v1/chat/completions": "https://example.com/v1/responses",
      "https://example.com": "https://example.com/v1/responses",
      "https://example.com/v1/responses/": "https://example.com/v1/responses",
    ]
    for (base, expected) in cases {
      XCTAssertEqual(OpenAIResponsesAPI.url(baseURL: base)?.absoluteString, expected, base)
    }
    XCTAssertNil(OpenAIResponsesAPI.url(baseURL: "  "))
  }

  func testRequestTranslatesMessagesTokensAndDropsTemperature() throws {
    var chat = OllamaProvider.ChatRequest(
      model: "gpt-5.4",
      messages: [
        .init(role: "system", content: [.init(type: "text", text: "Only JSON.", image_url: nil)]),
        .init(
          role: "user",
          content: [
            .init(type: "text", text: "Describe.", image_url: nil),
            .init(
              type: "image_url", text: nil, image_url: .init(url: "data:image/jpeg;base64,AAA=")),
          ]),
      ],
      temperature: 0.7,
      max_tokens: 8000
    )
    chat.reasoning = .init(effort: "low")

    let body = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: JSONEncoder().encode(OpenAIResponsesAPI.makeRequest(from: chat))) as? [String: Any])

    XCTAssertEqual(body["model"] as? String, "gpt-5.4")
    XCTAssertEqual(body["max_output_tokens"] as? Int, 8000)
    XCTAssertEqual(body["store"] as? Bool, false)
    XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], "low")
    XCTAssertNil(body["temperature"])
    XCTAssertNil(body["max_tokens"])
    XCTAssertNil(body["messages"])

    let input = try XCTUnwrap(body["input"] as? [[String: Any]])
    XCTAssertEqual(input.map { $0["role"] as? String }, ["system", "user"])
    let userParts = try XCTUnwrap(input[1]["content"] as? [[String: Any]])
    XCTAssertEqual(userParts[0]["type"] as? String, "input_text")
    XCTAssertEqual(userParts[0]["text"] as? String, "Describe.")
    XCTAssertNil(userParts[0]["image_url"])
    XCTAssertEqual(userParts[1]["type"] as? String, "input_image")
    XCTAssertEqual(userParts[1]["image_url"] as? String, "data:image/jpeg;base64,AAA=")
    XCTAssertNil(userParts[1]["text"])
  }

  func testOutputTextReadsMessageItemsAndSkipsReasoning() {
    let raw = #"""
      {"output":[
        {"type":"reasoning","summary":[]},
        {"type":"message","role":"assistant","content":[
          {"type":"output_text","text":"[{\"a\":"},
          {"type":"output_text","text":"1}]"}
        ]}
      ]}
      """#
    XCTAssertEqual(OpenAIResponsesAPI.outputText(from: Data(raw.utf8)), #"[{"a":1}]"#)
  }

  func testOutputTextPrefersConvenienceFieldAndReportsEmptyReplies() {
    XCTAssertEqual(
      OpenAIResponsesAPI.outputText(from: Data(#"{"output_text":"White","output":[]}"#.utf8)),
      "White")
    let reasoningOnly = #"{"status":"incomplete","output":[{"type":"reasoning"}]}"#
    XCTAssertNil(OpenAIResponsesAPI.outputText(from: Data(reasoningOnly.utf8)))
    XCTAssertNil(OpenAIResponsesAPI.outputText(from: Data("not json".utf8)))
  }

  func testConfigurationDefaultsToChatCompletionsAndRoundTripsResponses() throws {
    let legacy = #"{"preset":"custom","baseURL":"https://example.com/v1","modelID":"m"}"#
    let decoded = try JSONDecoder().decode(
      OpenAICompatibleConfiguration.self, from: Data(legacy.utf8))
    XCTAssertEqual(decoded.apiStyle, .chatCompletions)
    XCTAssertEqual(decoded.requestURL?.absoluteString, "https://example.com/v1/chat/completions")

    let responses = OpenAICompatibleConfiguration(
      preset: .custom, baseURL: "https://example.com/v1", modelID: "m", apiStyle: .responses)
    let roundTripped = try JSONDecoder().decode(
      OpenAICompatibleConfiguration.self, from: JSONEncoder().encode(responses))
    XCTAssertEqual(roundTripped, responses)
    XCTAssertEqual(roundTripped.requestURL?.absoluteString, "https://example.com/v1/responses")
    XCTAssertEqual(
      OpenAICompatibleRuntimeConfiguration(configuration: responses, bearerToken: nil).apiStyle,
      .responses)
  }
}
