import Foundation

/// The model Dayflow asks GitHub Copilot to use. Empty means the Copilot CLI's own default.
enum CopilotPreferences {
  static let modelKey = "llmCopilotModelId"

  static func modelID(from defaults: UserDefaults = .standard) -> String {
    defaults.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  /// Empty is fine (the default model). Otherwise one token, as `copilot help config` lists it.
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

/// Runs the GitHub Copilot CLI (`copilot -p`) as a plain inference call.
///
/// Each run starts in an empty temporary folder and attaches the frames with `--attachment`, so
/// the model sees the images directly. No tools are offered to the model, built-in MCP servers,
/// custom instructions, `ask_user` and auto-update are off, and shell, write and URL access are
/// denied. Copilot saves every prompt-mode run as a session (attachments included), so Dayflow
/// picks the session ID itself and deletes that session folder afterwards.
enum CopilotCLI {
  static let toolName = "copilot"
  static let timeoutSeconds: TimeInterval = 600
  /// `--available-tools` only lists tools the model may see. Naming a tool that doesn't exist
  /// leaves the model with none; an empty value would mean "no restriction".
  static let noToolsSentinel = "dayflow_no_tools"

  struct Output: Equatable {
    var text: String?
    var errorMessage: String?
    var sessionID: String?
    var exitCode: Int?
  }

  // MARK: - Locating the CLI

  /// The login-shell PATH first, then the usual Homebrew, npm and installer locations.
  static func resolveExecutable(fileManager: FileManager = .default) -> String? {
    if let path = ShellEnvironment.shared.executablePath(named: toolName) {
      return path
    }
    let home = fileManager.homeDirectoryForCurrentUser.path
    let candidates = [
      "/opt/homebrew/bin/copilot",
      "/usr/local/bin/copilot",
      "\(home)/.local/bin/copilot",
      "\(home)/.npm-global/bin/copilot",
    ]
    return candidates.first { fileManager.isExecutableFile(atPath: $0) }
  }

  static func isInstalled() -> Bool { resolveExecutable() != nil }

  static func version() -> String? {
    guard let executable = resolveExecutable() else { return nil }
    let result = LoginShellRunner.run(
      "\(LoginShellRunner.shellEscape(executable)) --version", timeout: 15)
    guard result.exitCode == 0 else { return nil }
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: .newlines).first
  }

  // MARK: - Models

  /// Reads the model IDs from the `model` entry of `copilot help config`, which lists each one
  /// as an indented `- "<id>"` line.
  static func parseModels(fromHelpConfig output: String) -> [String] {
    var models: [String] = []
    var inModelSection = false
    for rawLine in output.components(separatedBy: .newlines) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("`model`:") {
        inModelSection = true
        continue
      }
      guard inModelSection else { continue }
      if line.hasPrefix("- \""), line.hasSuffix("\""), line.count > 4 {
        let id = String(line.dropFirst(3).dropLast())
        if CopilotPreferences.isValidModelID(id), !id.isEmpty, !models.contains(id) {
          models.append(id)
        }
      } else if !models.isEmpty {
        break
      }
    }
    return models
  }

  static func availableModels() -> [String] {
    guard let executable = resolveExecutable() else { return [] }
    let result = LoginShellRunner.run(
      "\(LoginShellRunner.shellEscape(executable)) help config", timeout: 20)
    guard result.exitCode == 0 else { return [] }
    return parseModels(fromHelpConfig: result.stdout)
  }

  // MARK: - Command

  static func arguments(
    prompt: String, attachments: [String], model: String, sessionID: String
  ) -> [String] {
    var arguments = [
      "-p", prompt,
      "--output-format", "json",
      "--stream", "off",
      "--session-id", sessionID,
      "--available-tools", noToolsSentinel,
      "--deny-tool", "shell",
      "--deny-tool", "write",
      "--deny-tool", "url",
      "--disable-builtin-mcps",
      "--no-custom-instructions",
      "--no-ask-user",
      "--no-auto-update",
      "--disable-client-telemetry",
      "--no-color",
    ]
    for path in attachments {
      arguments.append(contentsOf: ["--attachment", path])
    }
    if !model.isEmpty {
      arguments.append(contentsOf: ["--model", model])
    }
    return arguments
  }

  static func commandLine(executable: String, arguments: [String]) -> String {
    ([executable] + arguments).map(LoginShellRunner.shellEscape).joined(separator: " ")
  }

  // MARK: - Output

  /// `--output-format json` prints one JSON event per line. The answer is the last
  /// `assistant.message` with text; the run ends with a `result` event.
  static func parse(_ stdout: String) -> Output {
    var output = Output()
    for line in stdout.split(whereSeparator: \.isNewline) {
      guard let data = line.data(using: .utf8),
        let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let type = event["type"] as? String
      else { continue }
      let payload = event["data"] as? [String: Any]
      switch type {
      case "assistant.message":
        if let content = (payload?["content"] as? String)?
          .trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty
        {
          output.text = content
        }
      case "result":
        output.sessionID = event["sessionId"] as? String
        output.exitCode = event["exitCode"] as? Int
      default:
        if type.hasSuffix(".error") || type == "error",
          let message = (payload?["message"] as? String) ?? (event["message"] as? String),
          !message.isEmpty
        {
          output.errorMessage = message
        }
      }
    }
    return output
  }

  /// The first meaningful stderr line, e.g. `Error: Model "x" from --model flag is not available.`
  static func stderrSummary(_ stderr: String) -> String? {
    stderr.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
  }

  // MARK: - Session cleanup

  static func sessionDirectory(
    id: String, environment: [String: String] = ProcessInfo.processInfo.environment,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> URL {
    let copilotHome =
      environment["COPILOT_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
      ?? home.appendingPathComponent(".copilot", isDirectory: true)
    return copilotHome.appendingPathComponent("session-state", isDirectory: true)
      .appendingPathComponent(id, isDirectory: true)
  }

  static func deleteSession(id: String) {
    let environment = ShellEnvironment.shared.current().launchEnvironment
    try? FileManager.default.removeItem(at: sessionDirectory(id: id, environment: environment))
  }

  // MARK: - Running

  /// Sends one message with optional images (JPEG or PNG bytes) and returns the reply text.
  static func run(
    prompt: String, images: [Data] = [], model: String, timeout: TimeInterval = timeoutSeconds
  ) throws -> String {
    guard CopilotPreferences.isValidModelID(model) else {
      throw failure(code: 2, "That Copilot model name isn't valid.")
    }
    guard let executable = resolveExecutable() else {
      ShellEnvironment.shared.reportCLINotFound(toolName)
      throw failure(
        code: 3,
        "GitHub Copilot CLI not found. Install it (brew install copilot-cli or "
          + "npm install -g @github/copilot) and run `copilot login`, then try again.")
    }

    let workingDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowCopilot-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: workingDirectory, withIntermediateDirectories: true)
    let sessionID = UUID().uuidString.lowercased()
    defer {
      try? FileManager.default.removeItem(at: workingDirectory)
      deleteSession(id: sessionID)
    }

    var attachments: [String] = []
    for (index, data) in images.enumerated() {
      let url = workingDirectory.appendingPathComponent(
        String(format: "frame_%02d.%@", index + 1, imageExtension(for: data)))
      try data.write(to: url, options: .atomic)
      attachments.append(url.path)
    }

    let command =
      "cd \(LoginShellRunner.shellEscape(workingDirectory.path)) && exec "
      + commandLine(
        executable: executable,
        arguments: arguments(
          prompt: prompt, attachments: attachments, model: model, sessionID: sessionID))
    let result = LoginShellRunner.run(command, timeout: timeout)
    let output = parse(result.stdout)

    if result.exitCode == -2 {
      throw failure(code: 4, "GitHub Copilot did not answer within \(Int(timeout)) seconds.")
    }
    if result.exitCode != 0 || (output.exitCode ?? 0) != 0 {
      let fallback = "GitHub Copilot exited with status \(result.exitCode)."
      throw failure(
        code: Int(result.exitCode),
        output.errorMessage ?? stderrSummary(result.stderr) ?? fallback)
    }
    guard let text = output.text, !text.isEmpty else {
      let reason = output.errorMessage ?? stderrSummary(result.stderr) ?? "empty reply"
      throw failure(code: 6, "Failed to parse response: \(reason) (GitHub Copilot).")
    }
    return text
  }

  static func imageExtension(for data: Data) -> String {
    data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
  }

  private static func failure(code: Int, _ message: String) -> NSError {
    NSError(domain: "CopilotCLI", code: code, userInfo: [NSLocalizedDescriptionKey: message])
  }
}
