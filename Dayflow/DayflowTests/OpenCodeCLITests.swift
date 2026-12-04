import XCTest

@testable import Dayflow

final class OpenCodeCLITests: XCTestCase {
  func testModelIDValidation() {
    XCTAssertTrue(OpenCodePreferences.isValidModelID("opencode/nemotron-3.5-super-vl-free"))
    XCTAssertTrue(OpenCodePreferences.isValidModelID(" opencode/x#high "))
    XCTAssertFalse(OpenCodePreferences.isValidModelID(""))
    XCTAssertFalse(OpenCodePreferences.isValidModelID("no-slash"))
    XCTAssertFalse(OpenCodePreferences.isValidModelID("/model"))
    XCTAssertFalse(OpenCodePreferences.isValidModelID("opencode/"))
    XCTAssertFalse(OpenCodePreferences.isValidModelID("open code/model"))
  }

  func testCommandPutsMessageBeforeFilesAndQuotesEverything() {
    let command = OpenCodeCLI.commandLine(
      executable: "/opt/open code/opencode", prompt: "It's a prompt; rm -rf /",
      model: "opencode/m", imagePaths: ["/tmp/a b.jpg", "/tmp/c.jpg"])
    XCTAssertEqual(
      command,
      "'/opt/open code/opencode' run 'It'\\''s a prompt; rm -rf /' --format json --archived "
        + "-m 'opencode/m' -f '/tmp/a b.jpg' -f '/tmp/c.jpg'")
  }

  func testParseJoinsTextAndReadsSessionID() {
    let output = """
      {"type":"step_start","sessionID":"ses_abc123","part":{}}
      {"type":"text","sessionID":"ses_abc123","part":{"type":"text","text":"{\\"segments\\":"}}
      not json
      {"type":"text","sessionID":"ses_abc123","part":{"type":"text","text":"[]}\\n"}}
      {"type":"step_finish","sessionID":"ses_abc123","part":{}}
      """
    let parsed = OpenCodeCLI.parse(output)
    XCTAssertEqual(parsed.sessionID, "ses_abc123")
    XCTAssertEqual(parsed.text, #"{"segments":[]}"#)
    XCTAssertNil(parsed.errorMessage)
  }

  func testParseReportsErrorEvents() {
    let parsed = OpenCodeCLI.parse(
      #"{"type":"error","sessionID":"ses_x","error":{"name":"APIError","data":{"message":"No credit"}}}"#
    )
    XCTAssertEqual(parsed.errorMessage, "No credit")
    XCTAssertEqual(parsed.text, "")
  }

  func testRequestFlattensToPromptAndImageFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let bytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
    let request = OllamaProvider.ChatRequest(
      model: "opencode/m",
      messages: [
        .init(
          role: "user",
          content: [
            .init(type: "text", text: "Describe these.", image_url: nil),
            .init(type: "text", text: "Screenshot at 00:00:10:", image_url: nil),
            .init(
              type: "image_url", text: nil,
              image_url: .init(url: "data:image/jpeg;base64,\(bytes.base64EncodedString())")),
          ])
      ])
    let flattened = try OpenCodeProvider.flatten(request, imageDirectory: directory)
    XCTAssertEqual(flattened.imagePaths.count, 1)
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: flattened.imagePaths[0])), bytes)
    XCTAssertEqual(
      flattened.prompt,
      "Describe these.\n\nScreenshot at 00:00:10:\n\n[attached image: frame_01.jpg]")
  }

  func testRejectsMalformedImageDataURL() {
    XCTAssertThrowsError(try OpenCodeProvider.imageData(fromDataURL: "https://example.com/a.jpg"))
  }

  func testProviderIDRoundTrips() {
    XCTAssertEqual(LLMProviderID(rawValue: "opencode"), .openCode)
    XCTAssertEqual(LLMProviderID.openCode.providerLabel, "opencode")
  }
}
