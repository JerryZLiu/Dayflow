//
//  AntigravityACPClient.swift
//  Dayflow
//
//  Secure Agent Client Protocol (ACP) stdio client for the unmodified Google
//  Antigravity CLI (`agy acp --stdio`).
//
//  Security architecture (defense in depth):
//  1. Zero modification to the user's `agy` binary or credentials (`agy login`).
//  2. Launches `agy acp --stdio --sandbox --disable-telemetry --include-default-customizations=false`
//     inside a fresh, empty per-run temporary working directory physically isolated
//     from `~/Library/Application Support/Dayflow/`.
//  3. Declares zero host capabilities (`fs: false`, `terminal: false`) and `mcpServers: []`,
//     and sets session mode to `plan` (read-only posture).
//  4. Sends screenshots inline as base64 ACP `image` blocks inside `session/prompt`,
//     so the model never needs file-read tools.
//  5. Enforces a protocol-level permission firewall: every `session/request_permission`
//     callback from the server is unconditionally rejected (`reject_once` / `cancelled`).
//  6. Cleans up ephemeral sessions via `agy conversations clean -y <uuid>` on close.
//

import Darwin
import Foundation

struct AntigravityInlineImage: Sendable {
  let label: String
  let path: String
  let mimeType: String

  init(label: String, path: String, mimeType: String = "image/jpeg") {
    self.label = label
    self.path = path
    self.mimeType = mimeType
  }
}

struct AntigravityACPTurnResult: Sendable {
  let sessionId: String
  let text: String
  let thinking: String
  let usage: TokenUsage?
  let deniedToolCalls: [String]
  let shellCommand: String
  let startedAt: Date
  let finishedAt: Date
  let stderr: String
}

/// Deletes a saved Antigravity conversation once Dayflow no longer needs it so
/// screenshots and screen-activity transcripts do not accumulate in `~/.gemini/`.
struct AntigravitySessionCleanup: Sendable {
  let sessionId: String

  static func isValidSessionID(_ id: String) -> Bool {
    UUID(uuidString: id) != nil
  }

  func cleanup() {
    guard Self.isValidSessionID(sessionId) else { return }
    let command = "agy conversations clean -y \(LoginShellRunner.shellEscape(sessionId))"
    let result = LoginShellRunner.run(command, timeout: 15)
    if result.exitCode != 0 {
      let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      print(
        "[AntigravityACP] Failed to clean up session \(sessionId): \(detail.isEmpty ? "exit \(result.exitCode)" : detail)"
      )
    }
  }
}

enum AntigravityACPError: LocalizedError {
  case cliNotFound
  case notSignedIn(String)
  case launchFailed(String)
  case protocolError(String)
  case serverError(code: Int, message: String)
  case timedOut(TimeInterval)
  case cancelled

  var errorDescription: String? {
    switch self {
    case .cliNotFound:
      return
        "Antigravity CLI (agy) not found. Install it and run 'agy login' in Terminal."
    case .notSignedIn(let detail):
      return detail.isEmpty
        ? "Antigravity CLI is not signed in. Run 'agy login' in Terminal to authenticate."
        : detail
    case .launchFailed(let detail):
      return "Failed to start Antigravity ACP server: \(detail)"
    case .protocolError(let detail):
      return "Antigravity ACP protocol error: \(detail)"
    case .serverError(_, let message):
      return message
    case .timedOut(let seconds):
      return "Antigravity ACP request timed out after \(Int(seconds)) seconds"
    case .cancelled:
      return "Antigravity ACP request was cancelled."
    }
  }
}

/// Manages a single isolated `agy acp --stdio` session, supporting one-shot or
/// multi-turn prompts (e.g. timeline validation retries without re-sending images)
/// and real-time text/thinking streaming for Dashboard Chat.
final class AntigravityACPSession: @unchecked Sendable {
  enum Constants {
    static let defaultTimeoutSeconds: TimeInterval = 300
    static let handshakeTimeoutSeconds: TimeInterval = 30
    static let readChunkSize = 64 * 1024
  }

  // MARK: - Pure Testable Helpers

  /// Launch flags for the unmodified `agy` CLI in hardened ACP stdio mode.
  /// Never passes `--dangerously-skip-permissions`.
  static func buildLaunchArguments() -> [String] {
    [
      "acp",
      "--stdio",
      "--sandbox",
      "--disable-telemetry",
      "--include-default-customizations=false",
    ]
  }

  static func buildShellCommand(
    executableCommand: String = "agy",
    workingDirectory: URL
  ) -> String {
    let args = buildLaunchArguments().joined(separator: " ")
    return "cd \(LoginShellRunner.shellEscape(workingDirectory.path)) && exec \(executableCommand) \(args)"
  }

  /// Builds the JSON-RPC response that unconditionally rejects a server tool permission
  /// request, preserving the exact request `id` type (string or number).
  static func buildPermissionDenialResponse(
    requestId: Any,
    options: [[String: Any]]?
  ) -> [String: Any] {
    let rejectOptionId = options?.first(where: { option in
      let kind = (option["kind"] as? String)?.lowercased() ?? ""
      return kind.contains("reject")
    })?["optionId"] as? String

    let outcome: [String: Any]
    if let rejectOptionId {
      outcome = [
        "outcome": "selected",
        "optionId": rejectOptionId,
      ]
    } else {
      outcome = ["outcome": "cancelled"]
    }

    return [
      "jsonrpc": "2.0",
      "id": requestId,
      "result": [
        "outcome": outcome
      ],
    ]
  }

  /// Encodes prompt text and optional inline images as ACP `ContentBlock` objects.
  static func buildPromptContentBlocks(
    prompt: String,
    images: [AntigravityInlineImage]
  ) throws -> [[String: Any]] {
    var blocks: [[String: Any]] = [
      ["type": "text", "text": prompt]
    ]
    for image in images {
      let data = try Data(contentsOf: URL(fileURLWithPath: image.path))
      if !image.label.isEmpty {
        blocks.append(["type": "text", "text": image.label])
      }
      blocks.append([
        "type": "image",
        "data": data.base64EncodedString(),
        "mimeType": image.mimeType,
      ])
    }
    return blocks
  }

  static func parseUsage(from dict: [String: Any]?) -> TokenUsage? {
    guard let dict else { return nil }
    let inputTotal = dict["inputTokens"] as? Int
    let output = dict["outputTokens"] as? Int
    let cachedRead = dict["cachedReadTokens"] as? Int ?? 0
    let cachedWrite = dict["cachedWriteTokens"] as? Int ?? 0
    guard inputTotal != nil || output != nil else { return nil }
    let nonCachedInput = max(0, (inputTotal ?? 0) - cachedRead)
    return TokenUsage(
      input: nonCachedInput,
      cachedInput: cachedRead,
      cacheCreationInput: cachedWrite,
      output: output ?? 0
    )
  }

  static func parseAvailableModels(fromSessionResult result: [String: Any])
    -> [AntigravityModelOption]?
  {
    guard let modelsDict = result["models"] as? [String: Any],
      let rawList = modelsDict["availableModels"] as? [[String: Any]]
    else {
      return nil
    }
    return rawList.compactMap { item in
      guard let id = item["modelId"] as? String, !id.isEmpty else { return nil }
      let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      return AntigravityModelOption(
        id: id,
        displayName: (name?.isEmpty == false ? name! : id)
      )
    }
  }

  static func makeIsolatedWorkingDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("Dayflow-agy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  // MARK: - Instance State

  let modelId: String
  let systemPromptAppend: String?
  let cleanupSessionOnClose: Bool
  let shellCommand: String

  private let workingDirectory: URL
  private let process: Process
  private let stdinHandle: FileHandle
  private let stdoutHandle: FileHandle
  private let stderrReader: LineCollector
  private let lineReader: AsyncLineBuffer
  private let writeLock = NSLock()
  private var nextRequestId: Int = 1
  private(set) var sessionId: String?
  private var isClosed = false

  private init(
    modelId: String,
    systemPromptAppend: String?,
    cleanupSessionOnClose: Bool,
    workingDirectory: URL,
    shellCommand: String,
    process: Process,
    stdinHandle: FileHandle,
    stdoutHandle: FileHandle,
    stderrReader: LineCollector
  ) {
    self.modelId = modelId
    self.systemPromptAppend = systemPromptAppend
    self.cleanupSessionOnClose = cleanupSessionOnClose
    self.workingDirectory = workingDirectory
    self.shellCommand = shellCommand
    self.process = process
    self.stdinHandle = stdinHandle
    self.stdoutHandle = stdoutHandle
    self.stderrReader = stderrReader
    self.lineReader = AsyncLineBuffer(handle: stdoutHandle)
  }

  /// Launches a hardened `agy acp --stdio` server, performs ACP `initialize`,
  /// opens or resumes a session, pins `modelId`, and enters `plan` mode.
  static func start(
    modelId: String = AntigravityModelPreference.load().modelId,
    systemPromptAppend: String? = nil,
    resumeSessionId: String? = nil,
    cleanupSessionOnClose: Bool = true
  ) throws -> AntigravityACPSession {
    if ShellEnvironment.shared.executablePath(named: "agy") == nil {
      _ = ShellEnvironment.shared.refreshIfOlder(than: 60, trigger: "agy_not_found")
      if ShellEnvironment.shared.executablePath(named: "agy") == nil {
        throw AntigravityACPError.cliNotFound
      }
    }

    let workingDirectory = try makeIsolatedWorkingDirectory()
    let shellCommand = buildShellCommand(workingDirectory: workingDirectory)
    let process = ShellEnvironment.shared.makeProcess(command: shellCommand)

    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    do {
      try process.run()
    } catch {
      try? FileManager.default.removeItem(at: workingDirectory)
      throw AntigravityACPError.launchFailed(error.localizedDescription)
    }

    let stderrReader = LineCollector(handle: stderrPipe.fileHandleForReading)
    stderrReader.start()

    let session = AntigravityACPSession(
      modelId: modelId,
      systemPromptAppend: systemPromptAppend,
      cleanupSessionOnClose: cleanupSessionOnClose,
      workingDirectory: workingDirectory,
      shellCommand: shellCommand,
      process: process,
      stdinHandle: stdinPipe.fileHandleForWriting,
      stdoutHandle: stdoutPipe.fileHandleForReading,
      stderrReader: stderrReader
    )

    do {
      try session.handshake(resumeSessionId: resumeSessionId)
    } catch {
      session.close()
      throw error
    }

    return session
  }

  private func handshake(resumeSessionId: String?) throws {
    // 1. Initialize with zero filesystem/terminal capabilities
    _ = try sendRequestAndWait(
      method: "initialize",
      params: [
        "protocolVersion": 1,
        "clientCapabilities": [
          "fs": [
            "readTextFile": false,
            "writeTextFile": false,
          ],
          "terminal": false,
        ],
        "clientInfo": [
          "name": "Dayflow",
          "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0",
        ],
      ],
      timeoutSeconds: Constants.handshakeTimeoutSeconds
    )

    // 2. Resume an existing chat session if requested, or open a clean new session
    var openedSessionId: String?
    var sessionAvailableModels: [AntigravityModelOption]?
    if let resumeSessionId, AntigravitySessionCleanup.isValidSessionID(resumeSessionId) {
      do {
        let resumeResult = try sendRequestAndWait(
          method: "session/resume",
          params: [
            "sessionId": resumeSessionId,
            "cwd": workingDirectory.path,
            "mcpServers": [],
          ],
          timeoutSeconds: Constants.handshakeTimeoutSeconds
        )
        openedSessionId = (resumeResult["sessionId"] as? String) ?? resumeSessionId
        sessionAvailableModels = Self.parseAvailableModels(fromSessionResult: resumeResult)
      } catch {
        print(
          "[AntigravityACP] Could not resume session \(resumeSessionId), creating a fresh session: \(error.localizedDescription)"
        )
      }
    }

    if openedSessionId == nil {
      var sessionParams: [String: Any] = [
        "cwd": workingDirectory.path,
        "mcpServers": [],
      ]
      if let systemPromptAppend, !systemPromptAppend.isEmpty {
        sessionParams["_meta"] = [
          "antigravity": [
            "systemPrompt": [
              "append": systemPromptAppend
            ]
          ]
        ]
      }
      let newResult = try sendRequestAndWait(
        method: "session/new",
        params: sessionParams,
        timeoutSeconds: Constants.handshakeTimeoutSeconds
      )
      guard let sid = newResult["sessionId"] as? String, !sid.isEmpty else {
        throw AntigravityACPError.protocolError("session/new did not return a sessionId")
      }
      openedSessionId = sid
      sessionAvailableModels = Self.parseAvailableModels(fromSessionResult: newResult)
    }

    guard let activeSessionId = openedSessionId else {
      throw AntigravityACPError.protocolError("Failed to establish ACP session")
    }
    self.sessionId = activeSessionId

    if let models = sessionAvailableModels, !models.isEmpty {
      AntigravityModelCatalog.saveCache(models)
    } else if sessionAvailableModels != nil {
      throw AntigravityACPError.protocolError(
        "Antigravity CLI could not fetch available models from Google. Check your network connection — if you use a local proxy, allow Local Network access for Dayflow in System Settings → Privacy & Security → Local Network (signed builds are required on macOS 15+)."
      )
    }

    // 3. Pin the chosen model (default: gemini-4-hydrogen-low)
    do {
      _ = try sendRequestAndWait(
        method: "session/set_model",
        params: [
          "sessionId": activeSessionId,
          "modelId": modelId,
        ],
        timeoutSeconds: Constants.handshakeTimeoutSeconds
      )
    } catch {
      if let models = sessionAvailableModels, !models.isEmpty,
        !models.contains(where: { $0.id == modelId })
      {
        let sample = models.prefix(6).map(\.id).joined(separator: ", ")
        throw AntigravityACPError.protocolError(
          "Selected Antigravity model '\(modelId)' is not available for your account. Pick another model in Settings → Providers (available: \(sample))."
        )
      }
      throw error
    }

    // 4. Enter `plan` mode (read-only posture) as an additional guardrail
    _ = try? sendRequestAndWait(
      method: "session/set_mode",
      params: [
        "sessionId": activeSessionId,
        "modeId": "plan",
      ],
      timeoutSeconds: Constants.handshakeTimeoutSeconds
    )
  }

  /// Runs a single prompt turn inside this live ACP session.
  /// Can be called multiple times (e.g. correction retries) without re-sending screenshots.
  func prompt(
    _ text: String,
    images: [AntigravityInlineImage] = [],
    timeoutSeconds: TimeInterval = Constants.defaultTimeoutSeconds,
    onEvent: ((ChatStreamEvent) -> Void)? = nil
  ) throws -> AntigravityACPTurnResult {
    guard let activeSessionId = sessionId else {
      throw AntigravityACPError.protocolError("Session not initialized")
    }

    let startedAt = Date()
    let contentBlocks = try Self.buildPromptContentBlocks(prompt: text, images: images)
    var collectedText = ""
    var collectedThinking = ""
    var latestUsage: TokenUsage?
    var deniedToolCalls: [String] = []

    let result = try sendRequestAndWait(
      method: "session/prompt",
      params: [
        "sessionId": activeSessionId,
        "prompt": contentBlocks,
      ],
      timeoutSeconds: timeoutSeconds,
      onNotification: { method, params in
        guard method == "session/update",
          let update = params["update"] as? [String: Any],
          let updateType = update["sessionUpdate"] as? String
        else { return }

        switch updateType {
        case "agent_message_chunk":
          if let content = update["content"] as? [String: Any],
            let delta = content["text"] as? String, !delta.isEmpty
          {
            collectedText += delta
            onEvent?(.textDelta(delta))
          }
        case "agent_thought_chunk":
          if let content = update["content"] as? [String: Any],
            let delta = content["text"] as? String, !delta.isEmpty
          {
            collectedThinking += delta
            onEvent?(.thinking(delta))
          }
        case "usage_update":
          if let meta = update["_meta"] as? [String: Any],
            let agyMeta = meta["antigravity"] as? [String: Any],
            let turnUsage = agyMeta["turnUsage"] as? [String: Any],
            let parsed = Self.parseUsage(from: turnUsage)
          {
            latestUsage = parsed
          }
        default:
          break
        }
      },
      onDeniedTool: { toolName in
        deniedToolCalls.append(toolName)
      }
    )

    if let resultUsage = Self.parseUsage(from: result["usage"] as? [String: Any]) {
      latestUsage = resultUsage
    }

    let finishedAt = Date()
    return AntigravityACPTurnResult(
      sessionId: activeSessionId,
      text: collectedText.trimmingCharacters(in: .whitespacesAndNewlines),
      thinking: collectedThinking.trimmingCharacters(in: .whitespacesAndNewlines),
      usage: latestUsage,
      deniedToolCalls: deniedToolCalls,
      shellCommand: shellCommand,
      startedAt: startedAt,
      finishedAt: finishedAt,
      stderr: stderrReader.snapshot()
    )
  }

  func cancelCurrentTurn() {
    guard let activeSessionId = sessionId, !isClosed else { return }
    let notification: [String: Any] = [
      "jsonrpc": "2.0",
      "method": "session/cancel",
      "params": ["sessionId": activeSessionId],
    ]
    _ = writeJSON(notification)
  }

  /// Gracefully closes the ACP session, terminates the subprocess, removes the
  /// isolated temp working directory, and deletes the saved conversation if ephemeral.
  func close() {
    guard !isClosed else { return }
    isClosed = true

    let capturedSessionId = sessionId

    if let activeSessionId = capturedSessionId, process.isRunning {
      let closeReq: [String: Any] = [
        "jsonrpc": "2.0",
        "id": allocateRequestId(),
        "method": "session/close",
        "params": ["sessionId": activeSessionId],
      ]
      _ = writeJSON(closeReq)
    }

    try? stdinHandle.close()
    if process.isRunning {
      process.terminate()
    }
    lineReader.stop()
    try? FileManager.default.removeItem(at: workingDirectory)

    if cleanupSessionOnClose, let capturedSessionId {
      AntigravitySessionCleanup(sessionId: capturedSessionId).cleanup()
    }
  }

  deinit {
    close()
  }

  // MARK: - JSON-RPC Transport

  private func allocateRequestId() -> Int {
    writeLock.lock()
    defer { writeLock.unlock() }
    let id = nextRequestId
    nextRequestId += 1
    return id
  }

  @discardableResult
  private func writeJSON(_ payload: [String: Any]) -> Bool {
    guard var data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
    data.append(0x0A)
    writeLock.lock()
    defer { writeLock.unlock() }
    return ChatCLIProcessRunner.writeStandardInput(data, to: stdinHandle)
  }

  private func sendRequestAndWait(
    method: String,
    params: [String: Any],
    timeoutSeconds: TimeInterval,
    onNotification: ((String, [String: Any]) -> Void)? = nil,
    onDeniedTool: ((String) -> Void)? = nil
  ) throws -> [String: Any] {
    let requestId = allocateRequestId()
    let message: [String: Any] = [
      "jsonrpc": "2.0",
      "id": requestId,
      "method": method,
      "params": params,
    ]
    guard writeJSON(message) else {
      throw classifyFailure(defaultMessage: "Failed to write \(method) request to agy acp stdin")
    }

    // Awake-time deadline (DispatchTime pauses while the Mac sleeps)
    let deadline = DispatchTime.now() + timeoutSeconds
    while true {
      if Task.isCancelled {
        cancelCurrentTurn()
        throw AntigravityACPError.cancelled
      }
      let now = DispatchTime.now()
      guard now < deadline else {
        cancelCurrentTurn()
        throw AntigravityACPError.timedOut(timeoutSeconds)
      }
      let remainingSeconds =
        Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000_000
      let pollWindow = min(1.0, max(0.05, remainingSeconds))

      guard let lineResult = lineReader.nextLine(timeout: pollWindow) else {
        continue
      }

      switch lineResult {
      case .eof:
        throw classifyFailure(defaultMessage: "Antigravity ACP server exited unexpectedly")
      case .line(let line):
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
          let data = trimmed.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { continue }

        // Server -> Client RPC request (e.g., session/request_permission)
        if let serverMethod = json["method"] as? String, let incomingId = json["id"] {
          handleServerRequest(
            method: serverMethod,
            id: incomingId,
            params: json["params"] as? [String: Any] ?? [:],
            onDeniedTool: onDeniedTool
          )
          continue
        }

        // Response matching our requestId
        if let responseId = json["id"] as? Int, responseId == requestId {
          if let errorDict = json["error"] as? [String: Any] {
            let code = errorDict["code"] as? Int ?? -1
            let message = errorDict["message"] as? String ?? "Unknown Antigravity ACP error"
            throw classifyServerError(code: code, message: message)
          }
          return json["result"] as? [String: Any] ?? [:]
        }

        // Notification from server
        if let notifMethod = json["method"] as? String {
          onNotification?(notifMethod, json["params"] as? [String: Any] ?? [:])
        }
      }
    }
  }

  /// Protocol-level permission firewall: unconditionally rejects all tool permission
  /// requests and denies any unexpected server-to-client RPC methods.
  private func handleServerRequest(
    method: String,
    id: Any,
    params: [String: Any],
    onDeniedTool: ((String) -> Void)?
  ) {
    if method == "session/request_permission" {
      let toolCall = params["toolCall"] as? [String: Any]
      let toolName = (toolCall?["name"] as? String) ?? (toolCall?["title"] as? String) ?? "unknown"
      let options = params["options"] as? [[String: Any]]
      print("[AntigravityACP] Blocked tool permission request: \(toolName)")
      onDeniedTool?(toolName)
      let response = Self.buildPermissionDenialResponse(requestId: id, options: options)
      _ = writeJSON(response)
      return
    }

    let errorResponse: [String: Any] = [
      "jsonrpc": "2.0",
      "id": id,
      "error": [
        "code": -32601,
        "message": "Method \(method) is not permitted by Dayflow.",
      ],
    ]
    _ = writeJSON(errorResponse)
  }

  private func classifyServerError(code: Int, message: String) -> Error {
    let lower = message.lowercased()
    if lower.contains("not signed in") || lower.contains("not logged in")
      || lower.contains("unauthenticated") || lower.contains("auth")
      && lower.contains("login")
    {
      return AntigravityACPError.notSignedIn(message)
    }
    return AntigravityACPError.serverError(code: code, message: message)
  }

  private func classifyFailure(defaultMessage: String) -> Error {
    let stderr = stderrReader.snapshot().trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = stderr.lowercased()
    if lower.contains("command not found") || (!process.isRunning && process.terminationStatus == 127)
    {
      return AntigravityACPError.cliNotFound
    }
    if lower.contains("not logged in") || lower.contains("not signed in")
      || lower.contains("agy login") || lower.contains("unauthenticated")
    {
      return AntigravityACPError.notSignedIn(stderr)
    }
    if !stderr.isEmpty {
      return AntigravityACPError.protocolError(String(stderr.prefix(1_000)))
    }
    return AntigravityACPError.protocolError(defaultMessage)
  }
}

// MARK: - Non-blocking Line Reader & Stderr Collector

private final class AsyncLineBuffer: @unchecked Sendable {
  enum ReadResult {
    case line(String)
    case eof
  }

  private let handle: FileHandle
  private let lock = NSLock()
  private let semaphore = DispatchSemaphore(value: 0)
  private var lines: [ReadResult] = []
  private var stopped = false

  init(handle: FileHandle) {
    self.handle = handle
    startReading()
  }

  private func startReading() {
    let fd = handle.fileDescriptor
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self else { return }
      var buffer = Data()
      var rawChunk = [UInt8](repeating: 0, count: 16 * 1024)
      while true {
        // Use POSIX read(2) instead of FileHandle.read(upToCount:): Foundation's
        // read(upToCount:) loops until the full count or EOF, which deadlocks on
        // interactive bidirectional stdio pipes like ACP.
        let bytesRead = Darwin.read(fd, &rawChunk, rawChunk.count)
        if bytesRead > 0 {
          buffer.append(rawChunk, count: bytesRead)
          while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newlineIndex]
            buffer.removeSubrange(buffer.startIndex...newlineIndex)
            if let line = String(data: lineData, encoding: .utf8) {
              self.enqueue(.line(line))
            }
          }
        } else if bytesRead == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          break
        }
      }

      if !buffer.isEmpty, let trailing = String(data: buffer, encoding: .utf8) {
        self.enqueue(.line(trailing))
      }
      self.enqueue(.eof)
    }
  }

  private func enqueue(_ item: ReadResult) {
    lock.lock()
    let shouldEnqueue = !stopped
    if shouldEnqueue {
      lines.append(item)
    }
    lock.unlock()
    if shouldEnqueue {
      semaphore.signal()
    }
  }

  func nextLine(timeout: TimeInterval) -> ReadResult? {
    let waitResult = semaphore.wait(timeout: .now() + timeout)
    guard waitResult == .success else { return nil }
    lock.lock()
    defer { lock.unlock() }
    guard !lines.isEmpty else { return nil }
    return lines.removeFirst()
  }

  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
    try? handle.close()
  }
}

private final class LineCollector: @unchecked Sendable {
  private let handle: FileHandle
  private let lock = NSLock()
  private var buffer = Data()

  init(handle: FileHandle) {
    self.handle = handle
  }

  func start() {
    let fd = handle.fileDescriptor
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self else { return }
      var rawChunk = [UInt8](repeating: 0, count: 8 * 1024)
      while true {
        let bytesRead = Darwin.read(fd, &rawChunk, rawChunk.count)
        if bytesRead > 0 {
          self.lock.lock()
          if self.buffer.count < 256 * 1024 {
            self.buffer.append(rawChunk, count: bytesRead)
          }
          self.lock.unlock()
        } else if bytesRead == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          break
        }
      }
    }
  }

  func snapshot() -> String {
    lock.lock()
    let copy = buffer
    lock.unlock()
    return String(data: copy, encoding: .utf8) ?? ""
  }
}
