import CoreGraphics
import ImageIO
import XCTest

@testable import Dayflow

final class CopilotCLITests: XCTestCase {
  func testSetupImageDecodesToRedPixels() throws {
    let data = try CopilotSetupTestView.redSquareJPEG()
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, 64)
    XCTAssertEqual(image.height, 64)
    let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try pixels.withUnsafeMutableBytes { buffer in
      let context = try XCTUnwrap(
        CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height,
          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    for offset in stride(from: 0, to: pixels.count, by: 4) {
      // JPEG is lossy, so allow small channel deviations from pure red.
      guard pixels[offset] > 242, pixels[offset + 1] < 13, pixels[offset + 2] < 13 else {
        XCTFail("Expected red at pixel \(offset / 4), got \(Array(pixels[offset..<offset + 4]))")
        return
      }
    }
  }

  func testModelIDValidation() {
    XCTAssertTrue(CopilotPreferences.isValidModelID(""))
    XCTAssertTrue(CopilotPreferences.isValidModelID("claude-sonnet-5.5"))
    XCTAssertFalse(CopilotPreferences.isValidModelID("two words"))
    XCTAssertFalse(CopilotPreferences.isValidModelID("--yolo"))
  }

  func testArgumentsDisableToolsAndAttachImages() {
    let arguments = CopilotCLI.arguments(
      prompt: "Describe", attachments: ["/tmp/a/frame_01.jpg", "/tmp/a/frame_02.jpg"],
      model: "gpt-6-luna", sessionID: "abc")

    XCTAssertEqual(Array(arguments.prefix(2)), ["-p", "Describe"])
    XCTAssertTrue(contains(arguments, "--output-format", "json"))
    XCTAssertTrue(contains(arguments, "--session-id", "abc"))
    XCTAssertTrue(contains(arguments, "--available-tools", CopilotCLI.noToolsSentinel))
    XCTAssertTrue(contains(arguments, "--deny-tool", "shell"))
    XCTAssertTrue(contains(arguments, "--deny-tool", "write"))
    XCTAssertTrue(contains(arguments, "--deny-tool", "url"))
    XCTAssertTrue(contains(arguments, "--model", "gpt-6-luna"))
    for flag in ["--disable-builtin-mcps", "--no-custom-instructions", "--no-ask-user"] {
      XCTAssertTrue(arguments.contains(flag), flag)
    }
    XCTAssertEqual(
      arguments.enumerated().filter { $0.element == "--attachment" }.map {
        arguments[$0.offset + 1]
      },
      ["/tmp/a/frame_01.jpg", "/tmp/a/frame_02.jpg"])
    for unsafe in ["--allow-all", "--allow-all-tools", "--yolo", "--allow-all-urls"] {
      XCTAssertFalse(arguments.contains(unsafe), unsafe)
    }
  }

  func testArgumentsOmitModelWhenDefault() {
    let arguments = CopilotCLI.arguments(
      prompt: "p", attachments: [], model: "", sessionID: "s")
    XCTAssertFalse(arguments.contains("--model"))
    XCTAssertFalse(arguments.contains("--attachment"))
  }

  func testCommandLineQuotesEveryArgument() {
    XCTAssertEqual(
      CopilotCLI.commandLine(executable: "/opt/homebrew/bin/copilot", arguments: ["-p", "It's; rm"]),
      "'/opt/homebrew/bin/copilot' '-p' 'It'\\''s; rm'")
  }

  func testParseReadsLastAssistantMessageAndResult() {
    let output = """
      {"type":"session.mcp_server_status_changed","data":{"serverName":"x"},"ephemeral":true}
      {"type":"user.message","data":{"content":"What colour?"}}
      {"type":"assistant.message","data":{"content":"","toolRequests":[]}}
      {"type":"assistant.message","data":{"content":" Red \\n","toolRequests":[]}}
      {"type":"assistant.turn_end","data":{"turnId":"0"}}
      {"type":"result","sessionId":"e7b7","exitCode":0}
      """
    let parsed = CopilotCLI.parse(output)
    XCTAssertEqual(parsed.text, "Red")
    XCTAssertEqual(parsed.sessionID, "e7b7")
    XCTAssertEqual(parsed.exitCode, 0)
    XCTAssertNil(parsed.errorMessage)
  }

  func testParseReportsErrorEvent() {
    let parsed = CopilotCLI.parse(
      #"{"type":"session.error","data":{"message":"Rate limited"}}"# + "\n"
        + #"{"type":"result","exitCode":1}"#)
    XCTAssertNil(parsed.text)
    XCTAssertEqual(parsed.errorMessage, "Rate limited")
    XCTAssertEqual(parsed.exitCode, 1)
  }

  func testParseModelsFromHelpConfig() {
    let help = """
        `mouse`: whether to enable mouse support.

        `model`: AI model to use for Copilot CLI, including custom and local models.
          - "claude-sonnet-5.5"
          - "gpt-6-luna"
          - "gpt-6-luna"

        `contextTier`: context window tier.
          - "default"
      """
    XCTAssertEqual(CopilotCLI.parseModels(fromHelpConfig: help), ["claude-sonnet-5.5", "gpt-6-luna"])
  }

  func testSessionDirectoryHonoursCopilotHome() {
    let home = URL(fileURLWithPath: "/Users/me")
    XCTAssertEqual(
      CopilotCLI.sessionDirectory(id: "s1", environment: [:], home: home).path,
      "/Users/me/.copilot/session-state/s1")
    XCTAssertEqual(
      CopilotCLI.sessionDirectory(id: "s1", environment: ["COPILOT_HOME": "/x/cp"], home: home)
        .path,
      "/x/cp/session-state/s1")
  }

  func testFlattenKeepsImageOrder() throws {
    let red = Data([0x89, 0x50, 0x4E, 0x47, 1])
    let jpeg = Data([0xFF, 0xD8, 2])
    let request = OllamaProvider.ChatRequest(
      model: "m",
      messages: [
        .init(
          role: "user",
          content: [
            .init(type: "text", text: "Look", image_url: nil),
            .init(
              type: "image_url", text: nil,
              image_url: .init(url: "data:image/png;base64,\(red.base64EncodedString())")),
            .init(
              type: "image_url", text: nil,
              image_url: .init(url: "data:image/jpeg;base64,\(jpeg.base64EncodedString())")),
          ])
      ],
      max_tokens: 10)
    let flattened = try CopilotProvider.flatten(request)
    XCTAssertEqual(flattened.images, [red, jpeg])
    XCTAssertEqual(flattened.prompt, "Look\n\n[attached image 1]\n\n[attached image 2]")
    XCTAssertEqual(CopilotCLI.imageExtension(for: red), "png")
    XCTAssertEqual(CopilotCLI.imageExtension(for: jpeg), "jpg")
  }

  private func contains(_ arguments: [String], _ flag: String, _ value: String) -> Bool {
    arguments.indices.dropLast().contains { arguments[$0] == flag && arguments[$0 + 1] == value }
  }
}
