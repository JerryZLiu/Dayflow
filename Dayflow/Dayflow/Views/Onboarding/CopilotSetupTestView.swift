import CoreGraphics
import ImageIO
import SwiftUI

/// Model picker and connection test for the GitHub Copilot provider.
///
/// The test sends one small red image and passes only if the reply names the colour, so a model
/// that can't read images fails here instead of on the first real batch.
struct CopilotSetupTestView: View {
  @Binding var modelID: String
  let onTestComplete: (Bool) -> Void

  @State private var isTesting = false
  @State private var resultMessage: String?
  @State private var resultIsSuccess = false
  @State private var models: [String] = []
  @State private var cliStatus: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let cliStatus {
        Text(cliStatus)
          .font(.custom("Figtree", size: 13))
          .foregroundColor(Color(hex: "727272"))
      }

      Text("Model (optional)")
        .font(.custom("Figtree", size: 14))
        .fontWeight(.semibold)
        .foregroundColor(Color(hex: "333333"))

      HStack(spacing: 8) {
        TextField("Copilot default", text: $modelID)
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 340)
        if !models.isEmpty {
          Menu("Choose model") {
            Button("Default") { modelID = "" }
            Divider()
            ForEach(models, id: \.self) { model in
              Button(model) { modelID = model }
            }
          }
          .fixedSize()
        }
      }

      Text("Leave empty to use Copilot's default model. The model must accept images.")
        .font(.custom("Figtree", size: 13))
        .foregroundColor(Color(hex: "727272"))

      Button(action: runTest) {
        Text(isTesting ? String(localized: "Testing…") : String(localized: "Test GitHub Copilot"))
      }
      .disabled(isTesting || !CopilotPreferences.isValidModelID(modelID))

      if let resultMessage {
        Text(resultMessage)
          .font(.custom("Figtree", size: 13))
          .foregroundColor(resultIsSuccess ? Color(hex: "1B7F3B") : Color(hex: "E91515"))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .task {
      let (version, available) = await Task.detached(priority: .utility) {
        (CopilotCLI.version(), CopilotCLI.availableModels())
      }.value
      models = available
      cliStatus =
        version.map { String(localized: "GitHub Copilot CLI detected (\($0))") }
        ?? String(localized: "GitHub Copilot CLI not detected")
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

  nonisolated static func check(model: String) async -> (success: Bool, message: String) {
    await Task.detached(priority: .userInitiated) {
      do {
        let reply = try CopilotCLI.run(
          prompt: "What colour is the attached image? Answer with one word.",
          images: [try redSquareJPEG()], model: model, timeout: 180)
        if reply.lowercased().contains("red") {
          return (true, String(localized: "Connected. The model read the test image."))
        }
        return (
          false,
          String(
            localized:
              "GitHub Copilot answered, but the model didn't read the image correctly. Pick a model that accepts images."
          )
        )
      } catch {
        return (false, error.localizedDescription)
      }
    }.value
  }

  nonisolated static func redSquareJPEG() throws -> Data {
    let size = 64
    var pixels = Data(repeating: 0, count: size * size * 3)
    for offset in stride(from: 0, to: pixels.count, by: 3) {
      pixels[offset] = 255
    }
    let data = NSMutableData()
    guard
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: pixels as CFData),
      let image = CGImage(
        width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 24,
        bytesPerRow: size * 3, space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let destination = CGImageDestinationCreateWithData(
        data as CFMutableData, "public.jpeg" as CFString, 1, nil)
    else {
      throw NSError(
        domain: "CopilotCLI", code: 8,
        userInfo: [NSLocalizedDescriptionKey: "Couldn't build the test image."])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw NSError(
        domain: "CopilotCLI", code: 8,
        userInfo: [NSLocalizedDescriptionKey: "Couldn't build the test image."])
    }
    return data as Data
  }
}
