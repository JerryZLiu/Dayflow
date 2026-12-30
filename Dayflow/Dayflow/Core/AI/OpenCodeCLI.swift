import Foundation

/// The model Dayflow asks the OpenCode CLI to use, as `provider/model`
/// (for example `opencode/nemotron-3.5-super-vl-free`). It has to accept images.
enum OpenCodePreferences {
  static let modelKey = "llmOpenCodeModelId"

  static func modelID(from defaults: UserDefaults = .standard) -> String {
    defaults.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  static func isValidModelID(_ value: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let slash = trimmed.firstIndex(of: "/") else { return false }
    return slash != trimmed.startIndex && trimmed.index(after: slash) != trimmed.endIndex
      && !trimmed.contains(where: \.isWhitespace)
  }

  @discardableResult
  static func save(modelID: String, to defaults: UserDefaults = .standard) -> Bool {
    let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    defaults.set(trimmed, forKey: modelKey)
    return self.modelID(from: defaults) == trimmed
  }

  static var isConfigured: Bool { isValidModelID(modelID()) }
}

/// Runs `opencode run` as a one-shot, image-aware model call.
///
/// Dayflow talks to OpenCode through its own CLI, not through OpenCode's HTTP endpoints, because
/// OpenCode's free models are only offered to the OpenCode client.
enum OpenCodeCLI {
  static let toolName = "opencode"
  static let timeoutSeconds: TimeInterval = 300

  struct Output: Equatable {
    var text: String
    var sessionID: String?
    var errorMessage: String?
  }

  // MARK: - Locating the CLI

  /// The `opencode` binary the user's login shell would run, or the installer's default spot.
  static func resolveExecutable() -> String? {
    let result = LoginShellRunner.run("command -v \(toolName)", timeout: 10)
    let path =
      result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: .newlines).last ?? ""
    if result.exitCode == 0, path.hasPrefix("/") { return path }
    let fallback = NSHomeDirectory() + "/.opencode/bin/opencode"
    return FileManager.default.isExecutableFile(atPath: fallback) ? fallback : nil
  }

  static func isInstalled() -> Bool { resolveExecutable() != nil }

  static func version() -> String? {
    guard let executable = resolveExecutable() else { return nil }
    let result = LoginShellRunner.run(
      "\(LoginShellRunner.shellEscape(executable)) --version", timeout: 10)
    guard result.exitCode == 0 else { return nil }
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: .newlines).first
  }

  /// Model ids OpenCode knows about, `provider/model`, one per line of `opencode models`.
  static func availableModels() -> [String] {
    guard let executable = resolveExecutable() else { return [] }
    let result = LoginShellRunner.run(
      "\(LoginShellRunner.shellEscape(executable)) models", timeout: 20)
    guard result.exitCode == 0 else { return [] }
    return result.stdout.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { isValidModelID($0) }
  }

  // MARK: - Command

  /// The message goes first and `-f` flags after it: a flag that takes several values would
  /// otherwise swallow the message as one more file.
  static func commandLine(
    executable: String, prompt: String, model: String, imagePaths: [String]
  ) -> String {
    var parts = [
      LoginShellRunner.shellEscape(executable), "run", LoginShellRunner.shellEscape(prompt),
      "--format", "json", "--archived", "-m", LoginShellRunner.shellEscape(model),
    ]
    for path in imagePaths {
      parts.append(contentsOf: ["-f", LoginShellRunner.shellEscape(path)])
    }
    return parts.joined(separator: " ")
  }

  // MARK: - Output

  /// Reads `--format json` output: one JSON event per line. Reply text comes from `text`
  /// events, and every event carries the session id.
  static func parse(_ stdout: String) -> Output {
    var output = Output(text: "", sessionID: nil, errorMessage: nil)
    for line in stdout.split(whereSeparator: \.isNewline) {
      guard let data = line.data(using: .utf8),
        let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { continue }
      if output.sessionID == nil, let id = event["sessionID"] as? String {
        output.sessionID = id
      }
      switch event["type"] as? String {
      case "text":
        if let part = event["part"] as? [String: Any], let text = part["text"] as? String {
          output.text += text
        }
      case "error":
        output.errorMessage = errorMessage(from: event["error"]) ?? "OpenCode reported an error."
      default:
        break
      }
    }
    output.text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return output
  }

  private static func errorMessage(from value: Any?) -> String? {
    if let text = value as? String { return text }
    guard let dictionary = value as? [String: Any] else { return nil }
    if let data = dictionary["data"] as? [String: Any], let message = data["message"] as? String {
      return message
    }
    return (dictionary["message"] as? String) ?? (dictionary["name"] as? String)
  }

  // MARK: - Running

  /// Sends one message, with optional images, and returns the reply text.
  ///
  /// Runs in an empty temporary folder so OpenCode finds no project to read, and deletes the
  /// session afterwards: OpenCode keeps every session, screenshots included, until told not to.
  static func run(
    prompt: String, imagePaths: [String] = [], model: String,
    timeout: TimeInterval = timeoutSeconds
  ) throws -> String {
    guard isValidModelID(model) else {
      throw failure(
        code: 2, "Choose an OpenCode model in Settings (for example opencode/<model>).")
    }
    guard let executable = resolveExecutable() else {
      throw failure(
        code: 3,
        "OpenCode CLI not found. Install it from opencode.ai and sign in, then try again.")
    }

    let workingDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowOpenCode-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: workingDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workingDirectory) }

    let command =
      "cd \(LoginShellRunner.shellEscape(workingDirectory.path)) && exec "
      + commandLine(executable: executable, prompt: prompt, model: model, imagePaths: imagePaths)
    let result = LoginShellRunner.run(command, timeout: timeout)
    let output = parse(result.stdout)

    if let sessionID = output.sessionID {
      deleteSession(sessionID, executable: executable, workingDirectory: workingDirectory)
    }

    if result.exitCode == -2 {
      throw failure(code: 4, "OpenCode did not answer within \(Int(timeout)) seconds.")
    }
    if let message = output.errorMessage {
      throw failure(code: 5, message)
    }
    guard result.exitCode == 0 else {
      let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      throw failure(
        code: Int(result.exitCode),
        "OpenCode exited with status \(result.exitCode)." + (detail.isEmpty ? "" : " \(detail)"))
    }
    guard !output.text.isEmpty else {
      throw failure(code: 6, "Failed to parse response: empty reply from OpenCode.")
    }
    return output.text
  }

  private static func deleteSession(_ id: String, executable: String, workingDirectory: URL) {
    // Ids look like `ses_…`; anything else could carry shell syntax.
    guard id.range(of: #"^ses_[A-Za-z0-9]+$"#, options: .regularExpression) != nil else {
      return
    }
    _ = LoginShellRunner.run(
      "cd \(LoginShellRunner.shellEscape(workingDirectory.path)) && "
        + "\(LoginShellRunner.shellEscape(executable)) session delete \(id)",
      timeout: 20)
  }

  private static func failure(code: Int, _ message: String) -> NSError {
    NSError(
      domain: "OpenCodeCLI", code: code, userInfo: [NSLocalizedDescriptionKey: message])
  }
}
