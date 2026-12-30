import AppKit
import SwiftUI

/// Model field and connection test for the OpenCode provider.
///
/// The test sends one small red image and passes only if the reply names the colour, so a model
/// that can't read images fails here instead of on the first real batch.
struct OpenCodeSetupTestView: View {
  @Binding var modelID: String
  let onTestComplete: (Bool) -> Void

  @State private var isTesting = false
  @State private var resultMessage: String?
  @State private var resultIsSuccess = false
  @State private var freeModels: [String] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Model")
        .font(.custom("Figtree", size: 14))
        .fontWeight(.semibold)
        .foregroundColor(Color(hex: "333333"))

      HStack(spacing: 8) {
        TextField("opencode/<model>", text: $modelID)
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 340)
        if !freeModels.isEmpty {
          Menu("Free models") {
            ForEach(freeModels, id: \.self) { model in
              Button(model) { modelID = model }
            }
          }
          .fixedSize()
        }
      }

      Text(
        "Use the provider/model form that `opencode models` prints. The model must accept images."
      )
      .font(.custom("Figtree", size: 13))
      .foregroundColor(Color(hex: "727272"))

      Button(action: runTest) {
        Text(isTesting ? String(localized: "Testing…") : String(localized: "Test OpenCode"))
      }
      .disabled(isTesting || !OpenCodePreferences.isValidModelID(modelID))

      if let resultMessage {
        Text(resultMessage)
          .font(.custom("Figtree", size: 13))
          .foregroundColor(resultIsSuccess ? Color(hex: "1B7F3B") : Color(hex: "E91515"))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .task {
      let models = await Task.detached(priority: .utility) { OpenCodeCLI.availableModels() }.value
      freeModels = models.filter { $0.hasSuffix("-free") }
    }
  }

  private func runTest() {
    let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    isTesting = true
    resultMessage = nil
    Task {
      let outcome = await Self.check(model: model)
      isTesting = false
      resultIsSuccess = outcome.success
      resultMessage = outcome.message
      onTestComplete(outcome.success)
    }
  }

  static func check(model: String) async -> (success: Bool, message: String) {
    await Task.detached(priority: .userInitiated) {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DayflowOpenCodeTest-\(UUID().uuidString)", isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("test.png")
        try redSquarePNG().write(to: imageURL)
        let reply = try OpenCodeCLI.run(
          prompt: "What colour is the attached image? Answer with one word.",
          imagePaths: [imageURL.path], model: model, timeout: 120)
        if reply.lowercased().contains("red") {
          return (true, String(localized: "Connected. The model read the test image."))
        }
        return (
          false,
          String(
            localized:
              "OpenCode answered, but the model didn't read the image correctly. Pick a model that accepts images."
          )
        )
      } catch {
        return (false, error.localizedDescription)
      }
    }.value
  }

  private static func redSquarePNG() throws -> Data {
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
        samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
    else {
      throw NSError(
        domain: "OpenCodeCLI", code: 8,
        userInfo: [NSLocalizedDescriptionKey: "Couldn't build the test image."])
    }
    for x in 0..<64 {
      for y in 0..<64 {
        bitmap.setColor(.red, atX: x, y: y)
      }
    }
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
      throw NSError(
        domain: "OpenCodeCLI", code: 8,
        userInfo: [NSLocalizedDescriptionKey: "Couldn't build the test image."])
    }
    return data
  }
}
