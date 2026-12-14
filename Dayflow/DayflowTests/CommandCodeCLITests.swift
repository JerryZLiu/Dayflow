import XCTest

@testable import Dayflow

final class CommandCodeCLITests: XCTestCase {
  func testModelIDValidation() {
    XCTAssertTrue(CommandCodePreferences.isValidModelID(""))
    XCTAssertTrue(CommandCodePreferences.isValidModelID("deepseek/deepseek-v4.1-flash"))
    XCTAssertFalse(CommandCodePreferences.isValidModelID("two words"))
    XCTAssertFalse(CommandCodePreferences.isValidModelID("--yolo"))
  }

  func testCommandIsReadOnlyAndQuoted() {
    let command = CommandCodeCLI.commandLine(
      executable: "/usr/local/bin/commandcode", prompt: "It's; rm -rf /", model: "a/b")
    XCTAssertEqual(
      command,
      "'/usr/local/bin/commandcode' -p 'It'\\''s; rm -rf /' --output-format json --no-session "
        + "--skip-onboarding --no-auto-update -m 'a/b'")
    XCTAssertFalse(command.contains("--yolo"))
    XCTAssertFalse(
      CommandCodeCLI.commandLine(executable: "/x", prompt: "p", model: "").contains(" -m "))
  }

  func testParseReadsFinalResultLine() {
    let output = """
      {"type":"event","event":{"type":"text_delta","delta":"Re"}}
      {"type":"result","subtype":"success","sessionId":"s","finalText":" Red. \\n"}
      """
    let parsed = CommandCodeCLI.parse(output)
    XCTAssertEqual(parsed.text, "Red.")
    XCTAssertEqual(parsed.subtype, "success")
  }

  func testParseReportsErrorResult() {
    let parsed = CommandCodeCLI.parse(
      #"{"type":"result","subtype":"error","error":"Out of credits","finalText":""}"#)
    XCTAssertEqual(parsed.subtype, "error")
    XCTAssertEqual(parsed.errorMessage, "Out of credits")
  }

  func testParseModelsSkipsHeadings() {
    let models = CommandCodeCLI.parseModels(
      """
      Available models  ·  3 models

      Open Source

      deepseek/deepseek-v4-pro                hybrid long-context reasoning
      moonshotai/kimi-k2.6                    long-horizon coding with vision
      """)
    XCTAssertEqual(models.map(\.id), ["deepseek/deepseek-v4-pro", "moonshotai/kimi-k2.6"])
    XCTAssertEqual(models.map(\.acceptsImages), [false, true])
  }

  func testExitCodeMessages() {
    XCTAssertNotNil(CommandCodeCLI.message(forExitCode: 3))
    XCTAssertNotNil(CommandCodeCLI.message(forExitCode: 10))
    XCTAssertNil(CommandCodeCLI.message(forExitCode: 1))
  }

  func testPromptNamesImagesOnlyWhenPresent() {
    XCTAssertEqual(CommandCodeCLI.promptWithImages("hi", imageNames: []), "hi")
    let prompt = CommandCodeCLI.promptWithImages("hi", imageNames: ["frame_01.jpg"])
    XCTAssertTrue(prompt.contains("frame_01.jpg"))
    XCTAssertTrue(prompt.hasSuffix("hi"))
  }

  func testRequestFlattensToPromptAndImageBytes() throws {
    let bytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
    let request = OllamaProvider.ChatRequest(
      model: "m",
      messages: [
        .init(
          role: "user",
          content: [
            .init(type: "text", text: "Describe.", image_url: nil),
            .init(
              type: "image_url", text: nil,
              image_url: .init(url: "data:image/jpeg;base64,\(bytes.base64EncodedString())")),
          ])
      ])
    let flattened = try CommandCodeProvider.flatten(request)
    XCTAssertEqual(flattened.images, [bytes])
    XCTAssertEqual(flattened.prompt, "Describe.\n\n[attached image: frame_01.jpg]")
  }

  func testProviderIDRoundTrips() {
    XCTAssertEqual(LLMProviderID(rawValue: "commandcode"), .commandCode)
  }
}
