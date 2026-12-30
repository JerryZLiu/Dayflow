import Foundation

/// The model Dayflow asks Command Code to use. Empty means Command Code's own default.
enum CommandCodePreferences {
  static let modelKey = "llmCommandCodeModelId"

  static func modelID(from defaults: UserDefaults = .standard) -> String {
    defaults.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  /// Empty is fine (the default model). Otherwise one token, as `--list-models` prints it.
  static func isValidModelID(_ value: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.contains(where: \.isWhitespace) && !trimmed.hasPrefix("-")
  }

  @discardableResult
  static func save(modelID: String, to defaults: UserDefaults = .standard) -> Bool {
    let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isValidModelID(trimmed) else { return false }
    defaults.set(trimmed, forKey: modelKey)
    return self.modelID(from: defaults) == trimmed
  }
}

/// Runs `commandcode -p` as a one-shot, image-aware model call.
///
/// Command Code reads images with its own file tool, so the frames are written into the folder
/// it runs in and the prompt names them. A headless run can read files but not write them or
/// run commands, and `--no-session` keeps the run (screenshots included) off disk.
enum CommandCodeCLI {
  static let toolName = "commandcode"
  static let timeoutSeconds: TimeInterval = 600

  struct Output: Equatable {
    var text: String?
    var subtype: String?
    var errorMessage: String?
  }

  // MARK: - Locating the CLI

  static func resolveExecutable() -> String? {
    let result = LoginShellRunner.run("command -v \(toolName)", timeout: 10)
    let path =
      result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: .newlines).last ?? ""
    return (result.exitCode == 0 && path.hasPrefix("/")) ? path : nil
  }

  static func isInstalled() -> Bool { resolveExecutable() != nil }

  /// Exit code 3 means not signed in.
  static func isSignedIn() -> Bool {
    guard let executable = resolveExecutable() else { return false }
    return LoginShellRunner.run(
      "\(LoginShellRunner.shellEscape(executable)) status", timeout: 15
    ).exitCode == 0
  }

  struct ModelInfo: Equatable {
    let id: String
    let summary: String
    var acceptsImages: Bool {
      let lower = summary.lowercased()
      return lower.contains("vision") || lower.contains("multimodal")
    }
  }

  /// Parses `--list-models`: rows of `<provider/model>  <description>`; headings are skipped.
  static func parseModels(_ output: String) -> [ModelInfo] {
    output.components(separatedBy: .newlines).compactMap { line in
      let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
      guard let first = parts.first, first.contains("/"), !first.contains(" ") else { return nil }
      return ModelInfo(
        id: String(first),
        summary: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
    }
  }

  static func availableModels() -> [ModelInfo] {
    guard let executable = resolveExecutable() else { return [] }
    let result = LoginShellRunner.run(
      "\(LoginShellRunner.shellEscape(executable)) --list-models", timeout: 30)
    guard result.exitCode == 0 else { return [] }
    return parseModels(result.stdout)
  }

  // MARK: - Command

  static func commandLine(executable: String, prompt: String, model: String) -> String {
    var parts = [
      LoginShellRunner.shellEscape(executable), "-p", LoginShellRunner.shellEscape(prompt),
      "--output-format", "json", "--no-session", "--skip-onboarding", "--no-auto-update",
    ]
    if !model.isEmpty { parts.append(contentsOf: ["-m", LoginShellRunner.shellEscape(model)]) }
    return parts.joined(separator: " ")
  }

  /// What the prompt says about the images in the working folder.
  static func promptWithImages(_ prompt: String, imageNames: [String]) -> String {
    guard !imageNames.isEmpty else { return prompt }
    return
      "The images mentioned below are files in the current working directory. Read each one "
      + "(\(imageNames.joined(separator: ", "))) before answering, and do not write files or "
      + "run commands.\n\n" + prompt
  }

  // MARK: - Output

  /// `--output-format json` prints NDJSON events and ends with one `result` line.
  static func parse(_ stdout: String) -> Output {
    var output = Output()
    for line in stdout.split(whereSeparator: \.isNewline) {
      guard let data = line.data(using: .utf8),
        let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        event["type"] as? String == "result"
      else { continue }
      output.subtype = event["subtype"] as? String
      output.text = (event["finalText"] as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if let error = event["error"] as? String {
        output.errorMessage = error
      } else if let error = event["error"] as? [String: Any] {
        output.errorMessage = (error["message"] as? String) ?? "Command Code reported an error."
      }
    }
    return output
  }

  static func message(forExitCode code: Int32) -> String? {
    switch code {
    case 3: return "Command Code isn't signed in. Run `commandcode login` in Terminal."
    case 4: return "Command Code was denied permission for something the request needed."
    case 5: return "Command Code is rate limiting this account. Try again later."
    case 6: return "Command Code couldn't reach the network."
    case 7: return "Command Code's service returned an error."
    case 9: return "The model returned no response."
    case 10: return "Command Code is out of credits."
    default: return nil
    }
  }

  // MARK: - Running

  /// Sends one message with optional images (JPEG or PNG bytes) and returns the reply text.
  static func run(
    prompt: String, images: [Data] = [], model: String, timeout: TimeInterval = timeoutSeconds
  ) throws -> String {
    guard CommandCodePreferences.isValidModelID(model) else {
      throw failure(code: 2, "That Command Code model name isn't valid.")
    }
    guard let executable = resolveExecutable() else {
      throw failure(
        code: 3,
        "Command Code CLI not found. Install it (npm install -g command-code) and run "
          + "`commandcode login`, then try again.")
    }

    let workingDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowCommandCode-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: workingDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workingDirectory) }

    var names: [String] = []
    for (index, data) in images.enumerated() {
      let name = String(format: "frame_%02d.jpg", index + 1)
      try data.write(to: workingDirectory.appendingPathComponent(name), options: .atomic)
      names.append(name)
    }

    let command =
      "cd \(LoginShellRunner.shellEscape(workingDirectory.path)) && exec "
      + commandLine(
        executable: executable, prompt: promptWithImages(prompt, imageNames: names),
        model: model)
    let result = LoginShellRunner.run(command, timeout: timeout)
    let output = parse(result.stdout)

    if result.exitCode == -2 {
      throw failure(code: 4, "Command Code did not answer within \(Int(timeout)) seconds.")
    }
    if result.exitCode != 0 {
      let fallback = "Command Code exited with status \(result.exitCode)."
      throw failure(
        code: Int(result.exitCode),
        output.errorMessage ?? message(forExitCode: result.exitCode) ?? fallback)
    }
    if output.subtype == "error" {
      throw failure(code: 5, output.errorMessage ?? "Command Code reported an error.")
    }
    guard let text = output.text, !text.isEmpty else {
      throw failure(code: 6, "Failed to parse response: empty reply from Command Code.")
    }
    return text
  }

  private static func failure(code: Int, _ message: String) -> NSError {
    NSError(
      domain: "CommandCodeCLI", code: code, userInfo: [NSLocalizedDescriptionKey: message])
  }
}
