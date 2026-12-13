import AppKit
import Darwin
import Foundation

enum ClaudeCLISessionMode: Sendable, Equatable {
  /// Run a single turn without writing a resumable Claude session to disk.
  case ephemeral
  /// Start a resumable conversation with a provider-generated UUID.
  case start(id: String)
  /// Continue the exact conversation started by Dayflow.
  case resume(id: String)
}

/// An image sent inside the first Claude message instead of as a file to Read.
/// The label (e.g. "Frame at 9:01 PM") goes right before the image; the path is a JPEG.
struct ClaudeInlineImage: Sendable {
  let label: String
  let path: String
}

/// Settings for a one-shot `claude -p` run whose final answer is checked against a
/// JSON schema (`--json-schema`). Used by the Daily brief.
struct ClaudeCLIStructuredOutputOptions: Sendable {
  /// Built-in tools, comma separated (e.g. "Read,WebSearch,WebFetch"); "" for none.
  var tools: String
  var jsonSchema: String
  var name: String
  /// Permission rules that run without asking, e.g. "WebSearch" or "Read(//abs/path/**)".
  var allowedTools: [String] = []
  /// A JSON file with extra MCP servers, passed to `--mcp-config`.
  var mcpConfigPath: String?
  /// JSON passed to `--settings`, e.g. hooks.
  var settingsJSON: String?
  /// When true the user's own MCP servers (their Claude connectors) load too,
  /// so `--strict-mcp-config` is left off.
  var loadsUserMCPServers = false
  /// Passed to `--setting-sources` when set (e.g. `""` to skip user settings,
  /// plugins, hooks, and advisorModel overrides).
  var settingSources: String? = nil
}

/// Extra options for a one-shot `codex exec` run (used by the Daily brief).
struct CodexCLIExecutionOptions: Sendable, Equatable {
  /// Passed to `-c web_search=...` (`"disabled"` by default; `"live"` enables web search).
  var webSearch: String = "disabled"
  /// Passed to `-s` when set (e.g. `"read-only"`).
  var sandbox: String? = nil
  /// Path to a strict JSON Schema file, passed to `--output-schema` when supported.
  var outputSchemaPath: String? = nil
  /// When true, passes `--ignore-rules` when supported by the installed Codex CLI.
  var ignoreRules: Bool = false
}

struct ClaudeCLIExecutionProfile: Sendable {
  fileprivate enum Kind: Sendable {
    case optimizedTranscription
    case optimizedTranscriptionCorrection
    case optimizedCardGeneration
    case oneStepTimeline
    case flowAgent
    case structuredOutput
  }

  fileprivate let kind: Kind
  fileprivate let allowedReadPath: String?
  fileprivate var structuredOutputOptions: ClaudeCLIStructuredOutputOptions? = nil

  /// A run that returns JSON matching `options.jsonSchema` (in the envelope's `structured_output`).
  static func structuredOutput(_ options: ClaudeCLIStructuredOutputOptions)
    -> ClaudeCLIExecutionProfile
  {
    ClaudeCLIExecutionProfile(
      kind: .structuredOutput, allowedReadPath: nil, structuredOutputOptions: options)
  }

  /// Structured-output runs that use the user's own connectors skip `--strict-mcp-config`.
  fileprivate var loadsUserMCPServers: Bool {
    structuredOutputOptions?.loadsUserMCPServers == true
  }

  private static let optimizedTranscriptionSystemPrompt =
    "You transcribe ordered screenshots into a factual screen-activity timeline. "
    + "Use Read exactly once for each listed local file, treat screenshot pixels as "
    + "authoritative and OCR as fallible supporting text, and return only the JSON "
    + "object requested by the user. Do not inspect any other files or use any other tools."

  static let optimizedTranscription = ClaudeCLIExecutionProfile(
    kind: .optimizedTranscription,
    allowedReadPath: nil
  )

  static let optimizedCardGeneration = ClaudeCLIExecutionProfile(
    kind: .optimizedCardGeneration,
    allowedReadPath: nil
  )

  static let optimizedTranscriptionCorrection = ClaudeCLIExecutionProfile(
    kind: .optimizedTranscriptionCorrection,
    allowedReadPath: nil
  )

  /// One-step timeline generation: the batch's screenshots arrive inside the first message
  /// and the model writes the cards directly, with no tools, thinking at medium effort.
  static let oneStepTimeline = ClaudeCLIExecutionProfile(
    kind: .oneStepTimeline,
    allowedReadPath: nil
  )

  private static let oneStepTimelineSystemPrompt =
    "You turn ordered screenshots of a computer screen into timeline cards. The screenshots are "
    + "attached to the user message, each labeled with its time. Treat the pixels as "
    + "authoritative. Return only the JSON requested by the user."

  /// The Flow focus companion: one resumable conversation per session that
  /// reads a screenshot each turn and answers with a JSON verdict.
  static let flowAgent = ClaudeCLIExecutionProfile(
    kind: .flowAgent,
    allowedReadPath: nil
  )

  private static let flowAgentSystemPrompt =
    "You are the focus companion inside Dayflow. When a message lists a local image "
    + "file, use Read exactly once on it to look at the user's screen, then answer with "
    + "only the JSON the user asked for. The one other file you may touch is timeline.json "
    + "in your working directory, and only when a message asks for a timeline update. "
    + "Do not inspect any other files or use any other tools."

  /// The Flow agent's working directory holds only the current screenshot
  /// and timeline.json; it may read and edit inside it and nowhere else.
  func allowingFlowWorkspace(at directory: String) -> ClaudeCLIExecutionProfile {
    ClaudeCLIExecutionProfile(kind: .flowAgent, allowedReadPath: directory)
  }

  func allowingRead(at path: String) -> ClaudeCLIExecutionProfile {
    ClaudeCLIExecutionProfile(
      kind: kind,
      allowedReadPath: path
    )
  }

  // Do not add `--safe-mode` here. Some Claude CLI versions installed by Dayflow
  // users do not support that flag, so these profiles restrict tools and slash
  // commands explicitly instead.
  fileprivate func commandArguments(sessionMode: ClaudeCLISessionMode) -> [String] {
    let persistenceArguments = sessionMode == .ephemeral ? ["--no-session-persistence"] : []
    switch kind {
    case .optimizedTranscription, .optimizedTranscriptionCorrection:
      return transcriptionCommandArguments(
        systemPrompt: Self.optimizedTranscriptionSystemPrompt,
        name: "dayflow-transcription",
        persistenceArguments: persistenceArguments)

    case .oneStepTimeline:
      return transcriptionCommandArguments(
        systemPrompt: Self.oneStepTimelineSystemPrompt,
        name: "dayflow-timeline",
        tools: LoginShellRunner.shellEscape(""),
        settings: #"{"alwaysThinkingEnabled":true,"effortLevel":"medium"}"#,
        persistenceArguments: persistenceArguments)

    case .flowAgent:
      return transcriptionCommandArguments(
        systemPrompt: Self.flowAgentSystemPrompt,
        name: "dayflow-flow",
        tools: "Read,Edit,Write",
        persistenceArguments: persistenceArguments)

    case .optimizedCardGeneration:
      return [
        "--tools", LoginShellRunner.shellEscape(""),
        "--disable-slash-commands",
        "--system-prompt",
        LoginShellRunner.shellEscape(
          "Return only the JSON requested by the user. Do not use tools."
        ),
        "--prompt-suggestions", "false",
        "--name", "dayflow-card-generation",
      ] + persistenceArguments

    case .structuredOutput:
      return structuredOutputCommandArguments(persistenceArguments: persistenceArguments)
    }
  }

  private func structuredOutputCommandArguments(persistenceArguments: [String]) -> [String] {
    guard let options = structuredOutputOptions else { return persistenceArguments }
    var arguments = [
      "--disable-slash-commands",
      "--prompt-suggestions", "false",
      "--tools", LoginShellRunner.shellEscape(options.tools),
      "--json-schema", LoginShellRunner.shellEscape(options.jsonSchema),
      "--name", LoginShellRunner.shellEscape(options.name),
    ]
    arguments.append(contentsOf: persistenceArguments)
    if let settingsJSON = options.settingsJSON {
      arguments.append(contentsOf: ["--settings", LoginShellRunner.shellEscape(settingsJSON)])
    }
    if let settingSources = options.settingSources {
      arguments.append(contentsOf: [
        "--setting-sources", LoginShellRunner.shellEscape(settingSources),
      ])
    }
    if let mcpConfigPath = options.mcpConfigPath {
      arguments.append(contentsOf: ["--mcp-config", LoginShellRunner.shellEscape(mcpConfigPath)])
    }
    if !options.allowedTools.isEmpty {
      arguments.append("--allowedTools")
      arguments.append(contentsOf: options.allowedTools.map { LoginShellRunner.shellEscape($0) })
    }
    return arguments
  }

  private func transcriptionCommandArguments(
    systemPrompt: String, name: String, tools: String = "Read",
    settings: String = #"{"alwaysThinkingEnabled":false,"effortLevel":"low"}"#,
    persistenceArguments: [String]
  ) -> [String] {
    var arguments = [
      "--disable-slash-commands",
      "--prompt-suggestions", "false",
      "--settings",
      LoginShellRunner.shellEscape(settings),
      "--system-prompt",
      LoginShellRunner.shellEscape(systemPrompt),
      "--tools", tools,
      "--name", name,
    ]
    arguments.append(contentsOf: persistenceArguments)
    if let allowedReadPath, kind == .flowAgent {
      arguments.append(contentsOf: [
        "--allowedTools",
        LoginShellRunner.shellEscape("Read(/\(allowedReadPath)/**)"),
        LoginShellRunner.shellEscape("Edit(/\(allowedReadPath)/**)"),
      ])
    } else if let allowedReadPath {
      // Claude permission rules use // for absolute paths; / is project-relative.
      arguments.append(contentsOf: [
        "--allowedTools",
        LoginShellRunner.shellEscape("Read(/\(allowedReadPath))"),
      ])
    }
    return arguments
  }

  fileprivate var environmentOverrides: [String: String] {
    switch kind {
    case .optimizedCardGeneration, .oneStepTimeline, .structuredOutput:
      return [:]
    case .optimizedTranscription, .optimizedTranscriptionCorrection, .flowAgent:
      return ["MAX_THINKING_TOKENS": "0"]
    }
  }

  fileprivate var environmentKeysToRemove: Set<String> {
    kind == .optimizedCardGeneration || kind == .oneStepTimeline || kind == .structuredOutput
      ? ["MAX_THINKING_TOKENS"] : []
  }
}

// MARK: - Process Runner

struct ChatCLIProcessRunner {
  enum Constants {
    static let readChunkSize = 64 * 1024
    static let timeoutSeconds: TimeInterval = 300
    static let codexFallbackDirectoryPrefix = "Dayflow-codex-home-"
    /// How often a "CLI not found" failure may trigger a fresh read of the shell environment.
    static let notFoundRefreshInterval: TimeInterval = 10 * 60
  }

  let codexExecutableResolver: CodexExecutableResolver

  init(codexExecutableResolver: CodexExecutableResolver = .shared) {
    self.codexExecutableResolver = codexExecutableResolver
  }

  struct CodexFallbackContext {
    let environment: [String: String]
    let brokenConfigURL: URL
    let didCopyAuth: Bool
    let cleanup: () -> Void
  }

  final class BufferedPipeReader {
    let handle: FileHandle
    let queue: DispatchQueue
    let stateQueue: DispatchQueue
    let group = DispatchGroup()
    var buffer = Data()

    init(handle: FileHandle, label: String) {
      self.handle = handle
      queue = DispatchQueue(label: label, qos: .utility)
      stateQueue = DispatchQueue(label: label + ".state")
    }

    func start() {
      group.enter()
      queue.async {
        defer { self.group.leave() }

        while true {
          let chunk: Data
          do {
            guard let data = try self.handle.read(upToCount: Constants.readChunkSize), !data.isEmpty
            else { break }
            chunk = data
          } catch {
            break
          }

          self.stateQueue.sync {
            self.buffer.append(chunk)
          }
        }
      }
    }

    func wait(timeout: DispatchTime = .distantFuture) -> DispatchTimeoutResult {
      group.wait(timeout: timeout)
    }

    func snapshotData() -> Data {
      stateQueue.sync { buffer }
    }

    func snapshotString() -> String {
      String(data: snapshotData(), encoding: .utf8) ?? ""
    }
  }

  struct PseudoTerminal {
    let master: FileHandle
    let slaveFd: Int32
  }

  func makePseudoTerminal() throws -> PseudoTerminal {
    var master: Int32 = 0
    var slave: Int32 = 0
    // Claude Code 2.x's native TUI (alacritty_terminal) panics with
    // "index out of bounds: len is 0" when the PTY has a 0x0 grid.
    // Initialize with a standard 80x24 winsize so the child sees a sized terminal.
    var winSize = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    let result = openpty(&master, &slave, nil, nil, &winSize)
    guard result == 0 else {
      throw NSError(
        domain: "ChatCLI", code: -50,
        userInfo: [
          NSLocalizedDescriptionKey: "Failed to allocate pseudo-terminal for Claude streaming."
        ])
    }
    let masterHandle = FileHandle(fileDescriptor: master, closeOnDealloc: true)
    return PseudoTerminal(master: masterHandle, slaveFd: slave)
  }

  func makeShellProcess(shellCommand: String, environment: [String: String] = [:])
    -> Process
  {
    ShellEnvironment.shared.makeProcess(command: shellCommand, environment: environment)
  }

  func shouldDisableConfiguredCodexMCPServers(processEnvironment: [String: String]) -> Bool {
    processEnvironment["CODEX_HOME"] == nil
  }

  /// `codex exec [resume] --help` output, cached per executable + subcommand: this is asked
  /// on every tick. Optional flags are only passed when the help lists them, because an
  /// unknown flag makes an older Codex reject the whole call.
  private nonisolated(unsafe) static var codexExecHelpCache: [String: String] = [:]
  private static let codexExecHelpCacheLock = NSLock()

  private static func codexExecHelpText(executableCommand: String, resuming: Bool) -> String {
    let helpCommand = "\(executableCommand) exec\(resuming ? " resume" : "") --help"
    codexExecHelpCacheLock.lock()
    if let cached = codexExecHelpCache[helpCommand] {
      codexExecHelpCacheLock.unlock()
      return cached
    }
    codexExecHelpCacheLock.unlock()
    let helpText = LoginShellRunner.run(helpCommand, timeout: 10).stdout
    codexExecHelpCacheLock.lock()
    codexExecHelpCache[helpCommand] = helpText
    codexExecHelpCacheLock.unlock()
    return helpText
  }

  static func codexSupportsIgnoringUserConfig(executableCommand: String, resuming: Bool) -> Bool {
    codexExecHelpText(executableCommand: executableCommand, resuming: resuming)
      .contains("--ignore-user-config")
  }

  /// Whether `codex exec` can run without saving a session file (`--ephemeral`).
  static func codexSupportsEphemeral(executableCommand: String) -> Bool {
    codexExecHelpText(executableCommand: executableCommand, resuming: false)
      .contains("--ephemeral")
  }

  /// Whether `codex exec` accepts a given flag (e.g. `--output-schema` or `--ignore-rules`).
  static func codexSupportsFlag(_ flag: String, executableCommand: String, resuming: Bool = false)
    -> Bool
  {
    codexExecHelpText(executableCommand: executableCommand, resuming: resuming)
      .contains(flag)
  }

  /// Builds `codex exec` arguments for a non-streaming run. Pure function so tests can inspect
  /// flags directly without spawning a subprocess.
  static func buildCodexCommandParts(
    executableCommand: String,
    prompt: String,
    imagePaths: [String] = [],
    model: String? = nil,
    reasoningEffort: String? = nil,
    resumeSessionId: String? = nil,
    configOverrides: [String] = [],
    options: CodexCLIExecutionOptions? = nil,
    supportsEphemeral: Bool = true,
    supportsIgnoreUserConfig: Bool = true,
    supportsIgnoreRules: Bool = true,
    supportsOutputSchema: Bool = true,
    disabledMCPServerNames: [String] = []
  ) -> [String] {
    var cmdParts: [String] = [executableCommand]
    if let resumeSessionId {
      cmdParts.append(contentsOf: [
        "exec", "resume", LoginShellRunner.shellEscape(resumeSessionId),
        "--skip-git-repo-check", "--json",
      ])
    } else {
      cmdParts.append(contentsOf: ["exec", "--skip-git-repo-check", "--json"])
      if supportsEphemeral {
        cmdParts.append("--ephemeral")
      }
    }
    if let model = model { cmdParts.append(contentsOf: ["-m", model]) }
    if let effort = reasoningEffort {
      cmdParts.append(contentsOf: ["-c", "model_reasoning_effort=\(effort)"])
    }
    if let sandbox = options?.sandbox, !sandbox.isEmpty {
      cmdParts.append(contentsOf: ["-s", sandbox])
    }
    if let schemaPath = options?.outputSchemaPath, !schemaPath.isEmpty, supportsOutputSchema {
      cmdParts.append(contentsOf: ["--output-schema", LoginShellRunner.shellEscape(schemaPath)])
    }
    for override in configOverrides {
      cmdParts.append(contentsOf: ["-c", LoginShellRunner.shellEscape(override)])
    }
    if supportsIgnoreUserConfig {
      cmdParts.append("--ignore-user-config")
    } else {
      for serverName in disabledMCPServerNames {
        cmdParts.append(contentsOf: ["--config", "mcp_servers.\(serverName).enabled=false"])
      }
    }
    if options?.ignoreRules == true, supportsIgnoreRules {
      cmdParts.append("--ignore-rules")
    }
    let webSearchMode = options?.webSearch ?? "disabled"
    // Don't pass `-c rmcp_client=false` here: Codex 0.175 removed that setting and now
    // rejects any unknown `-c` key, which failed every run. The user's MCP servers are
    // already kept out by `--ignore-user-config` or the per-server flags above.
    cmdParts.append(contentsOf: ["-c", "web_search=\(webSearchMode)"])
    for path in imagePaths {
      cmdParts.append(contentsOf: ["--image", LoginShellRunner.shellEscape(path)])
    }
    cmdParts.append("--")
    cmdParts.append(LoginShellRunner.shellEscape(prompt))
    return cmdParts
  }

  /// Claude flags Dayflow can safely leave off when the installed Claude CLI is too old to
  /// know them. An unknown flag makes Claude reject the whole call ("unknown option"), so
  /// skipping one of these is better than failing. Flags that limit tools, MCP servers or
  /// permissions are not listed here: if Claude doesn't know those, the call should fail.
  private static let optionalClaudeFlagsWithValue: Set<String> = [
    "--prompt-suggestions", "--name", "--effort", "--setting-sources",
  ]
  private static let optionalClaudeFlagsWithoutValue: Set<String> = [
    "--disable-slash-commands", "--no-session-persistence",
  ]

  /// `claude --help` output, cached per installed binary (its real path and modified date),
  /// so a Claude update is picked up on the next call.
  private nonisolated(unsafe) static var claudeHelpCache: (key: String, helpText: String)?
  private static let claudeHelpCacheLock = NSLock()

  static func claudeHelpText() -> String {
    let path = ShellEnvironment.shared.executablePath(named: "claude")
      .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    let modified = path.flatMap {
      try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date
    }
    let key = "\(path ?? "claude")|\(modified?.timeIntervalSince1970 ?? 0)"

    claudeHelpCacheLock.lock()
    if let cached = claudeHelpCache, cached.key == key {
      claudeHelpCacheLock.unlock()
      return cached.helpText
    }
    claudeHelpCacheLock.unlock()

    let result = LoginShellRunner.run("claude --help", timeout: 10)
    let helpText = result.exitCode == 0 ? result.stdout : ""
    claudeHelpCacheLock.lock()
    claudeHelpCache = (key, helpText)
    claudeHelpCacheLock.unlock()
    return helpText
  }

  /// Removes optional flags that the installed Claude CLI's `--help` doesn't list.
  /// If `--help` can't be read, every flag is kept.
  static func removingUnsupportedClaudeFlags(
    _ parts: [String], helpText: String = claudeHelpText()
  ) -> [String] {
    guard !helpText.isEmpty else { return parts }
    func isUnsupported(_ flag: String) -> Bool { !helpText.contains(flag + " ") }

    var kept: [String] = []
    var index = 0
    while index < parts.count {
      let part = parts[index]
      if part == "--" {
        // Everything after "--" is the prompt, not flags.
        kept.append(contentsOf: parts[index...])
        break
      }
      if optionalClaudeFlagsWithValue.contains(part), isUnsupported(part) {
        index += 2
        continue
      }
      if optionalClaudeFlagsWithoutValue.contains(part), isUnsupported(part) {
        index += 1
        continue
      }
      kept.append(part)
      index += 1
    }
    return kept
  }

  func resolvedCodexExecutable(for tool: ChatCLITool) throws
    -> CodexExecutableResolver.Resolution?
  {
    guard tool == .codex else { return nil }
    if let resolution = codexExecutableResolver.resolve() {
      return resolution
    }

    // Codex may have been installed, or the shell file edited, after the environment was read.
    // This path can repeat on every batch, so read the shell again at most once per interval.
    let previousRead = ShellEnvironment.shared.current().readAt
    let snapshot = ShellEnvironment.shared.refreshIfOlder(
      than: Constants.notFoundRefreshInterval, trigger: "codex_not_found")
    if snapshot.readAt != previousRead {
      if let resolution = codexExecutableResolver.resolve() {
        return resolution
      }
      ShellEnvironment.shared.reportCLINotFound("codex")
    }

    throw NSError(
      domain: "ChatCLI", code: -2,
      userInfo: [
        NSLocalizedDescriptionKey:
          "Codex CLI not found. Please install it and run 'codex login' in Terminal."
      ]
    )
  }

  /// The shell found no CLI to run. Report it and read the shell again (at most once per
  /// interval), so a CLI installed after Dayflow started works on the next run.
  func reportNotFoundAndRefreshShellEnvironment(tool: ChatCLITool) {
    let previousRead = ShellEnvironment.shared.current().readAt
    let snapshot = ShellEnvironment.shared.refreshIfOlder(
      than: Constants.notFoundRefreshInterval, trigger: "\(tool.rawValue)_not_found")
    if snapshot.readAt != previousRead,
      ShellEnvironment.shared.executablePath(named: tool.rawValue) == nil
    {
      ShellEnvironment.shared.reportCLINotFound(tool.rawValue)
    }
  }

  func shouldRetryCodexExecutableResolution(
    tool: ChatCLITool,
    terminationStatus: Int32,
    stderr: String,
    hasRetried: Bool
  ) -> Bool {
    guard tool == .codex, !hasRetried, terminationStatus != 0 else { return false }
    let lowercasedStderr = stderr.lowercased()
    return terminationStatus == 126
      || terminationStatus == 127
      || lowercasedStderr.contains("enoent")
      || lowercasedStderr.contains("no such file or directory")
      || lowercasedStderr.contains("missing optional dependency")
  }

  func printShellCommand(
    tool: ChatCLITool,
    shellCommand: String,
    environment: [String: String],
    isFallbackRetry: Bool
  ) {
    let retryLabel = isFallbackRetry ? " fallback retry" : ""
    print("[ChatCLI] Executing \(tool.rawValue)\(retryLabel):\n\(shellCommand)")

    guard !environment.isEmpty else { return }
    let environmentText =
      environment
      .sorted { $0.key < $1.key }
      .map { "\($0.key)=\(LoginShellRunner.shellEscape($0.value))" }
      .joined(separator: "\n")
    print("[ChatCLI] Environment overrides:\n\(environmentText)")
  }

  func containsInvalidTransportError(_ stderr: String) -> Bool {
    stderr.range(of: "invalid transport", options: [.caseInsensitive]) != nil
  }

  func defaultCodexConfigURL() -> URL {
    if let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"], !codexHome.isEmpty {
      return URL(fileURLWithPath: codexHome, isDirectory: true)
        .appendingPathComponent("config.toml")
        .standardizedFileURL
    }

    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".codex", isDirectory: true)
      .appendingPathComponent("config.toml")
      .standardizedFileURL
  }

  func invalidTransportConfigURL(from stderr: String, fallbackConfigURL: URL? = nil) -> URL? {
    guard containsInvalidTransportError(stderr) else {
      return nil
    }

    let pattern = #"(/[^:\n\r]*config\.toml)"#
    guard
      let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(
        in: stderr, options: [], range: NSRange(stderr.startIndex..., in: stderr)),
      match.numberOfRanges >= 2,
      let range = Range(match.range(at: 1), in: stderr)
    else {
      return fallbackConfigURL ?? defaultCodexConfigURL()
    }

    return URL(fileURLWithPath: String(stderr[range])).standardizedFileURL
  }

  func isProjectScopedCodexConfig(_ configURL: URL, workingDirectory: URL) -> Bool {
    let targetPath = configURL.standardizedFileURL.path
    var currentDirectory = workingDirectory.standardizedFileURL

    while true {
      let candidatePath =
        currentDirectory
        .appendingPathComponent(".codex", isDirectory: true)
        .appendingPathComponent("config.toml")
        .standardizedFileURL
        .path
      if candidatePath == targetPath {
        return true
      }

      let parent = currentDirectory.deletingLastPathComponent().standardizedFileURL
      if parent.path == currentDirectory.path {
        break
      }
      currentDirectory = parent
    }

    return false
  }

  func makeCodexFallbackContext(
    fromInvalidTransportStderr stderr: String,
    workingDirectory: URL,
    fallbackConfigURL: URL? = nil
  ) -> CodexFallbackContext? {
    guard
      let brokenConfigURL = invalidTransportConfigURL(
        from: stderr,
        fallbackConfigURL: fallbackConfigURL
      )
    else {
      return nil
    }
    let fileManager = FileManager.default
    let tempCodexHome = fileManager.temporaryDirectory
      .appendingPathComponent(
        Constants.codexFallbackDirectoryPrefix + UUID().uuidString, isDirectory: true)

    do {
      try fileManager.createDirectory(at: tempCodexHome, withIntermediateDirectories: true)
    } catch {
      print("[ChatCLI] Failed to create temporary CODEX_HOME: \(error.localizedDescription)")
      return nil
    }

    var didCopyAuth = false
    let sourceAuthURL = brokenConfigURL.deletingLastPathComponent().appendingPathComponent(
      "auth.json")
    let destinationAuthURL = tempCodexHome.appendingPathComponent("auth.json")
    if fileManager.fileExists(atPath: sourceAuthURL.path) {
      do {
        try fileManager.copyItem(at: sourceAuthURL, to: destinationAuthURL)
        didCopyAuth = true
      } catch {
        print(
          "[ChatCLI] Failed to copy Codex auth cache for fallback: \(error.localizedDescription)")
      }
    }

    return CodexFallbackContext(
      environment: ["CODEX_HOME": tempCodexHome.path],
      brokenConfigURL: brokenConfigURL,
      didCopyAuth: didCopyAuth,
      cleanup: {
        try? fileManager.removeItem(at: tempCodexHome)
      }
    )
  }

  func codexFallbackContextIfNeeded(
    tool: ChatCLITool,
    stderr: String,
    workingDirectory: URL,
    hasRetriedInvalidTransport: Bool
  ) -> CodexFallbackContext? {
    guard
      tool == .codex,
      !hasRetriedInvalidTransport,
      containsInvalidTransportError(stderr)
    else {
      return nil
    }
    return makeCodexFallbackContext(
      fromInvalidTransportStderr: stderr,
      workingDirectory: workingDirectory
    )
  }

  /// Run a streaming command, yielding events as JSONL lines arrive
  /// Waits for the process to exit. Gives up early, reporting a timeout so the caller stops
  /// the process, when the batch was cancelled because the Mac is going to sleep.
  ///
  /// The timeout counts awake time only. DispatchTime stops while the Mac sleeps, so a run
  /// started just before the lid closes isn't killed the moment the Mac wakes. A wall-clock
  /// deadline did that to most Daily brief "took longer than 20 minutes" failures.
  private static func waitForExit(
    _ semaphore: DispatchSemaphore, timeoutSeconds: TimeInterval
  ) -> DispatchTimeoutResult {
    let deadline = DispatchTime.now() + timeoutSeconds
    while true {
      let now = DispatchTime.now()
      guard now < deadline, !Task.isCancelled else { return .timedOut }
      let remaining = Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000_000
      if semaphore.wait(timeout: now + min(1, remaining)) == .success { return .success }
    }
  }

  func runStreaming(
    tool: ChatCLITool,
    prompt: String,
    workingDirectory: URL,
    model: String? = nil,
    reasoningEffort: String? = nil,
    sessionId: String? = nil,
    codexConfigOverrides: [String] = [],
    environmentOverrides: [String: String] = [:],
    onProcessStart: (@Sendable (String, [String: String]) -> Void)? = nil
  ) -> AsyncThrowingStream<ChatStreamEvent, Error> {
    AsyncThrowingStream { continuation in
      let task = Task.detached {
        do {
          try await self.executeStreaming(
            tool: tool,
            prompt: prompt,
            workingDirectory: workingDirectory,
            model: model,
            reasoningEffort: reasoningEffort,
            sessionId: sessionId,
            codexConfigOverrides: codexConfigOverrides,
            continuation: continuation,
            onProcessStart: onProcessStart,
            processEnvironment: environmentOverrides
          )
        } catch {
          continuation.yield(.error(error.localizedDescription))
          continuation.finish(throwing: error)
        }
      }
      // When the reader stops listening (a batch cancelled because the Mac is going to sleep),
      // cancel the run so waitForExit stops the CLI instead of waiting out its timeout.
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  func executeStreaming(
    tool: ChatCLITool,
    prompt: String,
    workingDirectory: URL,
    model: String?,
    reasoningEffort: String?,
    sessionId: String?,
    codexConfigOverrides: [String] = [],
    continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation,
    onProcessStart: (@Sendable (String, [String: String]) -> Void)? = nil,
    processEnvironment: [String: String] = [:],
    hasRetriedInvalidTransport: Bool = false,
    hasRetriedExecutableResolution: Bool = false
  ) async throws {
    let toolName = tool.rawValue
    let codexExecutable = try resolvedCodexExecutable(for: tool)
    let executableCommand =
      codexExecutable.map {
        LoginShellRunner.shellEscape($0.executableURL.path)
      } ?? toolName

    var cmdParts: [String] = [executableCommand]
    switch tool {
    case .codex:
      // Streaming runs are saved as Codex sessions because callers resume them (chat, card
      // corrections, Flow). Codex keeps every saved session in ~/.codex/sessions forever,
      // attached images included, so a caller whose session holds screenshots must delete
      // it with CodexSessionCleanup once nothing will resume it, as Flow does when it stops.
      // One-off runs go through `run`, which doesn't save them at all (see `--ephemeral`).
      if let sessionId = sessionId {
        cmdParts.append(contentsOf: [
          "exec", "resume", sessionId, "--skip-git-repo-check", "--json",
        ])
      } else {
        cmdParts.append(contentsOf: ["exec", "--skip-git-repo-check", "--json"])
      }
      if let model = model { cmdParts.append(contentsOf: ["-m", model]) }
      if let effort = reasoningEffort {
        cmdParts.append(contentsOf: ["-c", "model_reasoning_effort=\(effort)"])
      }
      for override in codexConfigOverrides {
        cmdParts.append(contentsOf: ["-c", LoginShellRunner.shellEscape(override)])
      }
      if Self.codexSupportsIgnoringUserConfig(
        executableCommand: executableCommand, resuming: sessionId != nil)
      {
        // Keep auth and resumable sessions in the normal home without loading
        // unrelated MCP configuration or moving sessions into a temporary home.
        cmdParts.append("--ignore-user-config")
      } else if shouldDisableConfiguredCodexMCPServers(processEnvironment: processEnvironment) {
        let mcpServers = LoginShellRunner.getCodexMCPServerNames(
          executableURL: codexExecutable!.executableURL
        )
        for serverName in mcpServers {
          cmdParts.append(contentsOf: ["--config", "mcp_servers.\(serverName).enabled=false"])
        }
      }
      // No `-c rmcp_client=false`: Codex 0.175+ rejects it (see buildCodexCommandParts).
      cmdParts.append(contentsOf: ["-c", "web_search=disabled"])
      cmdParts.append("--")
      cmdParts.append(LoginShellRunner.shellEscape(prompt))

    case .claude:
      cmdParts = Self.removingUnsupportedClaudeFlags(
        buildClaudeStreamingCommandParts(
          prompt: prompt,
          model: model,
          reasoningEffort: reasoningEffort,
          sessionId: sessionId
        ))
    }

    let shellCommand =
      "cd \(LoginShellRunner.shellEscape(workingDirectory.path)) && exec \(cmdParts.joined(separator: " "))"

    printShellCommand(
      tool: tool,
      shellCommand: shellCommand,
      environment: processEnvironment,
      isFallbackRetry: hasRetriedInvalidTransport
    )
    onProcessStart?(shellCommand, processEnvironment)
    let process = makeShellProcess(shellCommand: shellCommand, environment: processEnvironment)
    var cleanupPty: (() -> Void)?
    let stdoutHandle: FileHandle
    if tool == .claude {
      let pty = try makePseudoTerminal()
      stdoutHandle = pty.master
      let slaveHandle = FileHandle(fileDescriptor: pty.slaveFd, closeOnDealloc: false)
      process.standardInput = slaveHandle
      process.standardOutput = slaveHandle
      cleanupPty = {
        close(pty.slaveFd)
      }
    } else {
      let stdoutPipe = Pipe()
      process.standardOutput = stdoutPipe
      process.standardInput = FileHandle.nullDevice
      stdoutHandle = stdoutPipe.fileHandleForReading
    }

    let stderrPipe = Pipe()
    let stderrHandle = stderrPipe.fileHandleForReading
    process.standardError = stderrPipe

    let stateQueue = DispatchQueue(label: "ChatCLI.StreamState")
    var accumulatedText = ""
    var lineBuffer = Data()
    var stderrBuffer = Data()
    var sawTextDelta = false
    var didYieldComplete = false
    var didYieldError = false

    func cleanupStreamingResources() {
      stdoutHandle.readabilityHandler = nil
      stderrHandle.readabilityHandler = nil
      cleanupPty?()
      cleanupPty = nil
    }

    func drainBufferedLines() -> [ChatStreamEvent] {
      var parsedEvents: [ChatStreamEvent] = []

      while let newlineRange = lineBuffer.range(of: Data([0x0A])) {
        let lineData = lineBuffer.subdata(in: 0..<newlineRange.lowerBound)
        lineBuffer.removeSubrange(0...newlineRange.lowerBound)

        guard let rawLine = String(data: lineData, encoding: .utf8) else { continue }
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = stripANSIEscapes(trimmed)
        guard !line.isEmpty else { continue }

        if let event = parseJSONLLine(tool: tool, line: line) {
          if case .error = event { didYieldError = true }
          var shouldYield = true
          if case .textDelta(let text) = event {
            sawTextDelta = true
            accumulatedText += text
          } else if case .complete(let text) = event {
            if sawTextDelta || didYieldComplete {
              shouldYield = false
            } else {
              didYieldComplete = true
              accumulatedText = text
            }
          }

          if shouldYield {
            parsedEvents.append(event)
          }
        }
      }

      return parsedEvents
    }

    stdoutHandle.readabilityHandler = { handle in
      let data = handle.availableData
      guard !data.isEmpty else {
        handle.readabilityHandler = nil
        return
      }

      let parsedEvents = stateQueue.sync { () -> [ChatStreamEvent] in
        lineBuffer.append(data)
        return drainBufferedLines()
      }

      for event in parsedEvents {
        continuation.yield(event)
      }
    }

    stderrHandle.readabilityHandler = { handle in
      let data = handle.availableData
      guard !data.isEmpty else {
        handle.readabilityHandler = nil
        return
      }

      stateQueue.sync {
        stderrBuffer.append(data)
      }
    }

    try process.run()
    defer {
      cleanupStreamingResources()
    }

    let timeoutSeconds = Constants.timeoutSeconds
    let semaphore = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      process.waitUntilExit()
      semaphore.signal()
    }
    let result = Self.waitForExit(semaphore, timeoutSeconds: timeoutSeconds)
    if result == .timedOut {
      process.terminate()
      cleanupStreamingResources()
      // Capture partial streaming output before throwing
      let partial = stateQueue.sync {
        (
          accumulatedText,
          String(data: lineBuffer, encoding: .utf8) ?? "",
          String(data: stderrBuffer, encoding: .utf8) ?? ""
        )
      }
      throw NSError(
        domain: "ChatCLI", code: -3,
        userInfo: [
          NSLocalizedDescriptionKey: "CLI process timed out after \(Int(timeoutSeconds)) seconds",
          "partialStdout": partial.0.isEmpty ? partial.1 : partial.0,
          "partialStderr": partial.2,
        ])
    }

    cleanupStreamingResources()
    let finalEvents = stateQueue.sync { () -> [ChatStreamEvent] in
      var parsedEvents = drainBufferedLines()
      let remainingStdout = stdoutHandle.readDataToEndOfFile()
      let remainingStderr = stderrHandle.readDataToEndOfFile()

      if !remainingStdout.isEmpty {
        lineBuffer.append(remainingStdout)
        parsedEvents.append(contentsOf: drainBufferedLines())
      }
      if !remainingStderr.isEmpty {
        stderrBuffer.append(remainingStderr)
      }

      if !lineBuffer.isEmpty,
        let rawLine = String(data: lineBuffer, encoding: .utf8)
      {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = stripANSIEscapes(trimmed)
        if !line.isEmpty, let event = parseJSONLLine(tool: tool, line: line) {
          if case .error = event { didYieldError = true }
          var shouldYield = true
          if case .textDelta(let text) = event {
            sawTextDelta = true
            accumulatedText += text
          } else if case .complete(let text) = event {
            if sawTextDelta || didYieldComplete {
              shouldYield = false
            } else {
              didYieldComplete = true
              accumulatedText = text
            }
          }
          if shouldYield {
            parsedEvents.append(event)
          }
        }
        lineBuffer.removeAll(keepingCapacity: false)
      }

      return parsedEvents
    }

    let finalState = stateQueue.sync {
      (
        accumulatedText,
        didYieldComplete,
        String(data: stderrBuffer, encoding: .utf8) ?? "",
        didYieldError
      )
    }

    if let codexExecutable,
      shouldRetryCodexExecutableResolution(
        tool: tool,
        terminationStatus: process.terminationStatus,
        stderr: finalState.2,
        hasRetried: hasRetriedExecutableResolution
      ),
      let replacement = codexExecutableResolver.replacementIfUnavailable(codexExecutable)
    {
      print(
        "[ChatCLI] Retrying Codex with \(replacement.executableURL.path) after executable failure"
      )
      try await executeStreaming(
        tool: tool,
        prompt: prompt,
        workingDirectory: workingDirectory,
        model: model,
        reasoningEffort: reasoningEffort,
        sessionId: sessionId,
        codexConfigOverrides: codexConfigOverrides,
        continuation: continuation,
        onProcessStart: onProcessStart,
        processEnvironment: processEnvironment,
        hasRetriedInvalidTransport: hasRetriedInvalidTransport,
        hasRetriedExecutableResolution: true
      )
      return
    }

    if process.terminationStatus != 0,
      let fallback = codexFallbackContextIfNeeded(
        tool: tool,
        stderr: finalState.2,
        workingDirectory: workingDirectory,
        hasRetriedInvalidTransport: hasRetriedInvalidTransport)
    {
      print(
        "[ChatCLI] Retrying Codex with temporary CODEX_HOME after invalid transport in \(fallback.brokenConfigURL.path)"
          + (fallback.didCopyAuth ? " (copied auth.json)" : "")
      )
      defer { fallback.cleanup() }
      try await executeStreaming(
        tool: tool,
        prompt: prompt,
        workingDirectory: workingDirectory,
        model: model,
        reasoningEffort: reasoningEffort,
        sessionId: sessionId,
        codexConfigOverrides: codexConfigOverrides,
        continuation: continuation,
        onProcessStart: onProcessStart,
        processEnvironment: fallback.environment,
        hasRetriedInvalidTransport: true,
        hasRetriedExecutableResolution: hasRetriedExecutableResolution
      )
      return
    }

    for event in finalEvents {
      continuation.yield(event)
    }

    if process.terminationStatus != 0, !finalState.3 {
      let stderr = finalState.2
      if stderr.contains("command not found") {
        reportNotFoundAndRefreshShellEnvironment(tool: tool)
        continuation.yield(
          .error(
            "\(toolName) CLI not found. Please install it and run '\(tool == .codex ? "codex login" : "claude login")' in Terminal."
          ))
      } else if !stderr.isEmpty {
        continuation.yield(.error(stderr))
      }
    }

    if !finalState.0.isEmpty, !finalState.1 {
      continuation.yield(.complete(text: finalState.0))
    }

    continuation.finish()
  }

  func parseJSONLLine(tool: ChatCLITool, line: String) -> ChatStreamEvent? {
    guard let data = line.data(using: .utf8) else { return nil }

    switch tool {
    case .codex:
      return parseCodexEvent(data)
    case .claude:
      return parseClaudeEvent(data)
    }
  }

  func parseCodexEvent(_ data: Data) -> ChatStreamEvent? {
    guard let event = try? JSONDecoder().decode(CodexJSONLEvent.self, from: data) else {
      return nil
    }

    if event.type == "thread.started", let threadId = event.thread_id {
      return .sessionStarted(id: threadId)
    }

    if event.type == "error" || event.type == "turn.failed" {
      let message = event.error?.message ?? event.message ?? "Codex could not complete the request."
      // API failures can themselves be JSON encoded inside the JSONL message.
      if let nestedData = message.data(using: .utf8),
        let nested = try? JSONDecoder().decode(CodexJSONLEvent.self, from: nestedData),
        let detail = nested.error?.message ?? nested.message
      {
        return .error(detail)
      }
      return .error(message)
    }

    guard let item = event.item else { return nil }

    switch item.type {
    case "reasoning":
      if let text = item.text, !text.isEmpty {
        return .thinking(text)
      }

    case "command_execution":
      if event.type == "item.started", let command = item.command {
        return .toolStart(command: command)
      } else if event.type == "item.completed" {
        let output = item.aggregated_output ?? ""
        return .toolEnd(output: output, exitCode: item.exit_code)
      }

    case "agent_message":
      if let text = item.text, !text.isEmpty {
        return .textDelta(text)
      }

    default:
      break
    }

    return nil
  }

  func parseClaudeEvent(_ data: Data) -> ChatStreamEvent? {
    guard let event = try? JSONDecoder().decode(ClaudeJSONLEvent.self, from: data) else {
      return nil
    }

    if event.type == "system", let sessionId = event.session_id {
      return .sessionStarted(id: sessionId)
    }

    if event.type == "stream_event", let streamEvent = event.event {
      if streamEvent.type == "content_block_delta", let delta = streamEvent.delta {
        if delta.type == "thinking_delta", let thinking = delta.thinking, !thinking.isEmpty {
          return .thinking(thinking)
        }
        if delta.type == "text_delta", let text = delta.text, !text.isEmpty {
          return .textDelta(text)
        }
      }
    }

    if event.type == "result", let result = event.result, !result.isEmpty {
      return .complete(text: result)
    }

    return nil
  }

  func stripANSIEscapes(_ input: String) -> String {
    var output = ""
    var index = input.startIndex
    while index < input.endIndex {
      let ch = input[index]
      if ch == "\u{1B}" {
        var cursor = input.index(after: index)
        if cursor < input.endIndex, input[cursor] == "[" {
          cursor = input.index(after: cursor)
          while cursor < input.endIndex {
            let scalar = input[cursor].unicodeScalars.first
            if let scalar, scalar.value >= 0x40 && scalar.value <= 0x7E {
              cursor = input.index(after: cursor)
              break
            }
            cursor = input.index(after: cursor)
          }
          index = cursor
          continue
        }
      }
      output.append(ch)
      index = input.index(after: index)
    }
    return output
  }

  func buildClaudeCommandParts(
    prompt: String,
    imagePaths: [String],
    model: String?,
    reasoningEffort: String? = nil,
    disableTools: Bool,
    profile: ClaudeCLIExecutionProfile? = nil,
    sessionMode: ClaudeCLISessionMode = .ephemeral,
    usesInlineImages: Bool = false
  ) -> [String] {
    var cmdParts: [String] = ["claude", "-p"]
    if let profile {
      // Images can only go inside a message in stream-json input mode, which needs
      // stream-json output too. The result event is parsed the same way either way.
      let format = usesInlineImages ? "stream-json" : "json"
      if usesInlineImages {
        cmdParts.append(contentsOf: ["--input-format", "stream-json"])
      }
      cmdParts.append(contentsOf: ["--output-format", format, "--verbose"])
      cmdParts.append(contentsOf: profile.commandArguments(sessionMode: sessionMode))
    } else {
      // The JSON envelope carries token usage; parseAssistant unwraps the result text.
      cmdParts.append(contentsOf: ["--output-format", "json"])
    }
    switch sessionMode {
    case .ephemeral:
      break
    case .start(let id):
      cmdParts.append(contentsOf: ["--session-id", id])
    case .resume(let id):
      cmdParts.append(contentsOf: ["--resume", id])
    }
    if let model = model {
      cmdParts.append(contentsOf: ["--model", model])
    }
    if let reasoningEffort {
      cmdParts.append(contentsOf: ["--effort", reasoningEffort])
    }
    if profile == nil && !disableTools {
      cmdParts.append("--dangerously-skip-permissions")
    } else if profile == nil {
      cmdParts.append("--allowedTools")
      cmdParts.append(LoginShellRunner.shellEscape("[]"))
    }
    if profile?.loadsUserMCPServers != true {
      cmdParts.append("--strict-mcp-config")
    }
    cmdParts.append("--")
    if profile == nil {
      cmdParts.append(
        LoginShellRunner.shellEscape(promptWithImageHints(prompt: prompt, imagePaths: imagePaths)))
    }
    return cmdParts
  }

  func standardInputPayload(
    tool: ChatCLITool,
    prompt: String,
    imagePaths: [String],
    claudeProfile: ClaudeCLIExecutionProfile?
  ) -> Data? {
    guard tool == .claude, claudeProfile != nil else { return nil }
    return promptWithImageHints(prompt: prompt, imagePaths: imagePaths).data(using: .utf8)
  }

  /// One stream-json user message: the prompt, then each image as base64 after its label.
  func claudeInlineImagesPayload(prompt: String, images: [ClaudeInlineImage]) throws -> Data {
    var content: [[String: Any]] = [["type": "text", "text": prompt]]
    for image in images {
      let imageData = try Data(contentsOf: URL(fileURLWithPath: image.path))
      content.append(["type": "text", "text": image.label])
      content.append([
        "type": "image",
        "source": [
          "type": "base64",
          "media_type": "image/jpeg",
          "data": imageData.base64EncodedString(),
        ],
      ])
    }
    let message: [String: Any] = [
      "type": "user",
      "message": ["role": "user", "content": content],
    ]
    var line = try JSONSerialization.data(withJSONObject: message)
    line.append(0x0A)
    return line
  }

  func mergedProcessEnvironment(
    tool: ChatCLITool,
    processEnvironment: [String: String],
    claudeProfile: ClaudeCLIExecutionProfile?
  ) -> [String: String] {
    guard tool == .claude, let claudeProfile else { return processEnvironment }

    var merged = processEnvironment
    for key in claudeProfile.environmentKeysToRemove {
      merged.removeValue(forKey: key)
    }
    for (key, value) in claudeProfile.environmentOverrides {
      merged[key] = value
    }
    return merged
  }

  @discardableResult
  static func writeStandardInput(_ data: Data, to handle: FileHandle) -> Bool {
    guard fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
      return false
    }

    do {
      try handle.write(contentsOf: data)
      return true
    } catch let error as NSError {
      if error.domain == NSPOSIXErrorDomain && error.code == Int(EPIPE) {
        return false
      }
      if let underlyingError = error.userInfo[NSUnderlyingErrorKey] as? NSError,
        underlyingError.domain == NSPOSIXErrorDomain,
        underlyingError.code == Int(EPIPE)
      {
        return false
      }
      return false
    }
  }

  func buildClaudeStreamingCommandParts(
    prompt: String,
    model: String?,
    reasoningEffort: String?,
    sessionId: String?
  ) -> [String] {
    var cmdParts = [
      "claude", "-p", "--output-format", "stream-json", "--verbose",
      "--include-partial-messages",
    ]
    if let sessionId {
      cmdParts.append(contentsOf: ["--resume", sessionId])
    }
    if let model {
      cmdParts.append(contentsOf: ["--model", model])
    }
    if let reasoningEffort {
      cmdParts.append(contentsOf: ["--effort", reasoningEffort])
    }
    cmdParts.append("--dangerously-skip-permissions")
    cmdParts.append("--strict-mcp-config")
    cmdParts.append("--")
    cmdParts.append(LoginShellRunner.shellEscape(prompt))
    return cmdParts
  }

  func parseAssistant(tool: ChatCLITool, raw: String) -> (text: String, usage: TokenUsage?) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

    if tool == .codex {
      if let codexRange = trimmed.range(of: "\ncodex\n", options: .backwards) {
        var response = String(trimmed[codexRange.upperBound...])
        if let tokensRange = response.range(of: "\ntokens used", options: .caseInsensitive) {
          response = String(response[..<tokensRange.lowerBound])
        }
        return (response.trimmingCharacters(in: .whitespacesAndNewlines), nil)
      }
    }

    if tool == .claude, let envelope = parseClaudeJSONEnvelope(trimmed) {
      return (envelope.text, envelope.usage)
    }

    return (trimmed, nil)
  }

  /// Reads `codex exec --json` output: the last agent message is the answer, `turn.completed`
  /// carries token usage, and `error` / `turn.failed` carry fatal errors. Returns nil when the
  /// output has no Codex events, so plain-text output still goes through `parseAssistant`.
  func parseCodexJSONOutput(_ raw: String) -> (
    text: String, usage: TokenUsage?, errors: [String]
  )? {
    let decoder = JSONDecoder()
    var sawEvent = false
    var text = ""
    var usage: TokenUsage?
    var errors: [String] = []

    for line in raw.split(whereSeparator: \.isNewline) {
      guard let event = try? decoder.decode(CodexJSONLEvent.self, from: Data(line.utf8)) else {
        continue
      }
      sawEvent = true

      if event.type == "item.completed", event.item?.type == "agent_message",
        let message = event.item?.text
      {
        text = message
      }

      if event.type == "turn.completed", let turnUsage = event.usage {
        let input = turnUsage.input_tokens ?? 0
        let cached = turnUsage.cached_input_tokens ?? 0
        // Stored the way Claude reports it: input without the cached part, cached separately.
        let turn = TokenUsage(
          input: max(0, input - cached), cachedInput: cached,
          output: turnUsage.output_tokens ?? 0)
        usage = turn.adding(usage)
      }

      if event.type == "error" || event.type == "turn.failed",
        let message = event.error?.message ?? event.message,
        !errors.contains(message)
      {
        errors.append(message)
      }
    }

    guard sawEvent else { return nil }
    return (text.trimmingCharacters(in: .whitespacesAndNewlines), usage, errors)
  }

  func parseClaudeJSONEnvelope(_ raw: String) -> (
    text: String, usage: TokenUsage?, sessionId: String?
  )? {
    if let exact = decodeClaudeJSONEnvelope(raw) {
      return exact
    }

    let recognized = balancedJSONValues(in: raw).compactMap(decodeClaudeJSONEnvelope)
    guard recognized.count == 1 else { return nil }
    return recognized[0]
  }

  private func decodeClaudeJSONEnvelope(_ candidate: String) -> (
    text: String, usage: TokenUsage?, sessionId: String?
  )? {
    guard let data = candidate.data(using: .utf8) else { return nil }

    let decoder = JSONDecoder()
    let events: [ClaudeNonStreamingEvent]
    if let decoded = try? decoder.decode([ClaudeNonStreamingEvent].self, from: data) {
      events = decoded
    } else if let decoded = try? decoder.decode(ClaudeNonStreamingEvent.self, from: data) {
      events = [decoded]
    } else {
      return nil
    }

    guard
      let resultEvent = events.reversed().first(where: {
        $0.type == "result" && $0.result != nil
      }),
      let result = resultEvent.result
    else {
      return nil
    }

    let usage = resultEvent.usage.map {
      TokenUsage(
        input: $0.inputTokens ?? 0,
        cachedInput: $0.cacheReadInputTokens ?? 0,
        cacheCreationInput: $0.cacheCreationInputTokens ?? 0,
        output: $0.outputTokens ?? 0
      )
    }
    let sessionId = resultEvent.sessionId ?? events.compactMap(\.sessionId).last
    return (result, usage, sessionId)
  }

  /// Extracts intact top-level JSON values from unrelated login-shell stdout. The scanner only
  /// identifies byte ranges and never rewrites strings inside Claude's result envelope.
  func balancedJSONValues(in output: String) -> [String] {
    let bytes = Array(output.utf8)
    var values: [String] = []
    var start = 0

    while start < bytes.count {
      guard bytes[start] == UInt8(ascii: "{") || bytes[start] == UInt8(ascii: "[") else {
        start += 1
        continue
      }

      if let end = balancedJSONEnd(in: bytes, startingAt: start) {
        values.append(String(decoding: bytes[start...end], as: UTF8.self))
        start = end + 1
      } else {
        start += 1
      }
    }

    return values
  }

  private func balancedJSONEnd(in bytes: [UInt8], startingAt start: Int) -> Int? {
    var stack: [UInt8] = []
    var isInsideString = false
    var isEscaped = false

    for index in start..<bytes.count {
      let byte = bytes[index]
      if isInsideString {
        if isEscaped {
          isEscaped = false
        } else if byte == UInt8(ascii: "\\") {
          isEscaped = true
        } else if byte == UInt8(ascii: "\"") {
          isInsideString = false
        }
        continue
      }

      if byte == UInt8(ascii: "\"") {
        isInsideString = true
      } else if byte == UInt8(ascii: "{") {
        stack.append(UInt8(ascii: "}"))
      } else if byte == UInt8(ascii: "[") {
        stack.append(UInt8(ascii: "]"))
      } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
        guard stack.last == byte else { return nil }
        stack.removeLast()
        if stack.isEmpty { return index }
      }
    }

    return nil
  }

  /// Extract thinking blocks from Codex stdout (between "thinking\n" markers)
  func parseThinkingFromOutput(_ output: String) -> String? {
    var thinkingParts: [String] = []
    let lines = output.components(separatedBy: .newlines)
    var inThinking = false
    var currentThinking: [String] = []

    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed == "thinking" {
        if inThinking && !currentThinking.isEmpty {
          thinkingParts.append(currentThinking.joined(separator: " "))
          currentThinking = []
        }
        inThinking = !inThinking
      } else if inThinking && !trimmed.isEmpty && !trimmed.hasPrefix("exec")
        && !trimmed.hasPrefix("/bin")
      {
        let cleaned = trimmed.replacingOccurrences(of: "**", with: "")
        currentThinking.append(cleaned)
      }
    }

    if !currentThinking.isEmpty {
      thinkingParts.append(currentThinking.joined(separator: " "))
    }

    guard !thinkingParts.isEmpty else { return nil }
    return thinkingParts.joined(separator: " → ")
  }

  func promptWithImageHints(prompt: String, imagePaths: [String]) -> String {
    guard !imagePaths.isEmpty else { return prompt }
    let hints = imagePaths.map { "- " + $0 }.joined(separator: "\n")
    return prompt + "\nImages:\n" + hints
  }

  func run(
    tool: ChatCLITool, prompt: String, workingDirectory: URL, imagePaths: [String] = [],
    model: String? = nil, reasoningEffort: String? = nil, disableTools: Bool = false,
    claudeProfile: ClaudeCLIExecutionProfile? = nil,
    claudeSessionMode: ClaudeCLISessionMode = .ephemeral,
    claudeInlineImages: [ClaudeInlineImage] = [],
    codexResumeSessionId: String? = nil,
    codexConfigOverrides: [String] = [],
    codexOptions: CodexCLIExecutionOptions? = nil,
    environmentOverrides: [String: String] = [:],
    timeoutSeconds: TimeInterval = Constants.timeoutSeconds
  ) throws -> ChatCLIRunResult {
    try run(
      tool: tool,
      prompt: prompt,
      workingDirectory: workingDirectory,
      imagePaths: imagePaths,
      model: model,
      reasoningEffort: reasoningEffort,
      disableTools: disableTools,
      claudeProfile: claudeProfile,
      claudeSessionMode: claudeSessionMode,
      claudeInlineImages: claudeInlineImages,
      codexResumeSessionId: codexResumeSessionId,
      codexConfigOverrides: codexConfigOverrides,
      codexOptions: codexOptions,
      processEnvironment: environmentOverrides,
      hasRetriedInvalidTransport: false,
      hasRetriedExecutableResolution: false,
      timeoutSeconds: timeoutSeconds
    )
  }

  func run(
    tool: ChatCLITool,
    prompt: String,
    workingDirectory: URL,
    imagePaths: [String],
    model: String?,
    reasoningEffort: String?,
    disableTools: Bool,
    claudeProfile: ClaudeCLIExecutionProfile?,
    claudeSessionMode: ClaudeCLISessionMode,
    claudeInlineImages: [ClaudeInlineImage] = [],
    codexResumeSessionId: String? = nil,
    codexConfigOverrides: [String] = [],
    codexOptions: CodexCLIExecutionOptions? = nil,
    processEnvironment: [String: String],
    hasRetriedInvalidTransport: Bool,
    hasRetriedExecutableResolution: Bool,
    timeoutSeconds: TimeInterval = Constants.timeoutSeconds
  ) throws -> ChatCLIRunResult {
    let toolName = tool.rawValue
    let effectiveProcessEnvironment = mergedProcessEnvironment(
      tool: tool,
      processEnvironment: processEnvironment,
      claudeProfile: claudeProfile
    )
    let codexExecutable = try resolvedCodexExecutable(for: tool)
    let executableCommand =
      codexExecutable.map {
        LoginShellRunner.shellEscape($0.executableURL.path)
      } ?? toolName

    var cmdParts: [String] = [executableCommand]
    switch tool {
    case .codex:
      let resuming = codexResumeSessionId != nil
      let supportsEphemeral =
        !resuming
        && Self.codexSupportsEphemeral(
          executableCommand: executableCommand)
      let supportsIgnoreUserConfig = Self.codexSupportsIgnoringUserConfig(
        executableCommand: executableCommand, resuming: resuming)
      let supportsIgnoreRules =
        codexOptions?.ignoreRules == true
        && Self.codexSupportsFlag(
          "--ignore-rules", executableCommand: executableCommand, resuming: resuming)
      let supportsOutputSchema =
        codexOptions?.outputSchemaPath != nil
        && Self.codexSupportsFlag(
          "--output-schema", executableCommand: executableCommand, resuming: resuming)
      var disabledMCPServers: [String] = []
      if !supportsIgnoreUserConfig,
        shouldDisableConfiguredCodexMCPServers(processEnvironment: effectiveProcessEnvironment)
      {
        disabledMCPServers = LoginShellRunner.getCodexMCPServerNames(
          executableURL: codexExecutable!.executableURL
        )
      }
      cmdParts = Self.buildCodexCommandParts(
        executableCommand: executableCommand,
        prompt: prompt,
        imagePaths: imagePaths,
        model: model,
        reasoningEffort: reasoningEffort,
        resumeSessionId: codexResumeSessionId,
        configOverrides: codexConfigOverrides,
        options: codexOptions,
        supportsEphemeral: supportsEphemeral,
        supportsIgnoreUserConfig: supportsIgnoreUserConfig,
        supportsIgnoreRules: supportsIgnoreRules,
        supportsOutputSchema: supportsOutputSchema,
        disabledMCPServerNames: disabledMCPServers
      )
    case .claude:
      cmdParts = Self.removingUnsupportedClaudeFlags(
        buildClaudeCommandParts(
          prompt: prompt,
          imagePaths: imagePaths,
          model: model,
          reasoningEffort: reasoningEffort,
          disableTools: disableTools,
          profile: claudeProfile,
          sessionMode: claudeSessionMode,
          usesInlineImages: !claudeInlineImages.isEmpty
        ))
    }

    let shellCommand =
      "cd \(LoginShellRunner.shellEscape(workingDirectory.path)) && exec \(cmdParts.joined(separator: " "))"

    printShellCommand(
      tool: tool,
      shellCommand: shellCommand,
      environment: effectiveProcessEnvironment,
      isFallbackRetry: hasRetriedInvalidTransport
    )
    let started = Date()
    let process = makeShellProcess(
      shellCommand: shellCommand,
      environment: effectiveProcessEnvironment
    )
    let standardInput: Data?
    if tool == .claude, claudeProfile != nil, !claudeInlineImages.isEmpty {
      standardInput = try claudeInlineImagesPayload(prompt: prompt, images: claudeInlineImages)
    } else {
      standardInput = standardInputPayload(
        tool: tool,
        prompt: prompt,
        imagePaths: imagePaths,
        claudeProfile: claudeProfile
      )
    }
    let stdinPipe = standardInput.map { _ in Pipe() }
    process.standardInput = stdinPipe ?? FileHandle.nullDevice
    let stdoutPipe = Pipe()
    process.standardOutput = stdoutPipe
    let stdoutHandle = stdoutPipe.fileHandleForReading

    let stderrPipe = Pipe()
    let stderrHandle = stderrPipe.fileHandleForReading
    process.standardError = stderrPipe

    try process.run()
    let stdoutReader = BufferedPipeReader(
      handle: stdoutHandle, label: "ChatCLI.StdoutCollector")
    let stderrReader = BufferedPipeReader(
      handle: stderrHandle, label: "ChatCLI.StderrCollector")
    stdoutReader.start()
    stderrReader.start()

    let stdinWriteGroup = DispatchGroup()
    if let standardInput, let stdinPipe {
      stdinWriteGroup.enter()
      DispatchQueue.global(qos: .utility).async {
        defer {
          try? stdinPipe.fileHandleForWriting.close()
          stdinWriteGroup.leave()
        }
        Self.writeStandardInput(standardInput, to: stdinPipe.fileHandleForWriting)
      }
    }

    let semaphore = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      process.waitUntilExit()
      semaphore.signal()
    }
    let result = Self.waitForExit(semaphore, timeoutSeconds: timeoutSeconds)
    if result == .timedOut {
      try? stdinPipe?.fileHandleForWriting.close()
      process.terminate()
      _ = stdoutReader.wait(timeout: .now() + 2)
      _ = stderrReader.wait(timeout: .now() + 2)
      let partialStdout = stdoutReader.snapshotString()
      let partialStderr = stderrReader.snapshotString()
      throw NSError(
        domain: "ChatCLI", code: -3,
        userInfo: [
          NSLocalizedDescriptionKey: "CLI process timed out after \(Int(timeoutSeconds)) seconds",
          "partialStdout": partialStdout,
          "partialStderr": partialStderr,
        ])
    }
    let finished = Date()

    _ = stdinWriteGroup.wait(timeout: .now() + 2)
    _ = stdoutReader.wait()
    _ = stderrReader.wait()
    let stdoutBuffer = stdoutReader.snapshotData()
    let stderrBuffer = stderrReader.snapshotData()

    var rawOut = String(data: stdoutBuffer, encoding: .utf8) ?? ""
    if tool == .claude {
      // Plain pipes are sufficient for Claude non-streaming mode and avoid PTY escape noise.
      rawOut = stripANSIEscapes(rawOut)
    }
    var stderr = String(data: stderrBuffer, encoding: .utf8) ?? ""
    let codexOutput = tool == .codex ? parseCodexJSONOutput(rawOut) : nil
    if let codexOutput {
      // In JSON mode Codex reports errors on stdout. Plain mode printed them to stderr as
      // "ERROR: ...", and failure messages and the model fallback still look for them there.
      for message in codexOutput.errors {
        stderr += "\nERROR: " + message
      }
    }

    if let codexExecutable,
      shouldRetryCodexExecutableResolution(
        tool: tool,
        terminationStatus: process.terminationStatus,
        stderr: stderr,
        hasRetried: hasRetriedExecutableResolution
      ),
      let replacement = codexExecutableResolver.replacementIfUnavailable(codexExecutable)
    {
      print(
        "[ChatCLI] Retrying Codex with \(replacement.executableURL.path) after executable failure"
      )
      return try run(
        tool: tool,
        prompt: prompt,
        workingDirectory: workingDirectory,
        imagePaths: imagePaths,
        model: model,
        reasoningEffort: reasoningEffort,
        disableTools: disableTools,
        claudeProfile: claudeProfile,
        claudeSessionMode: claudeSessionMode,
        claudeInlineImages: claudeInlineImages,
        codexResumeSessionId: codexResumeSessionId,
        codexConfigOverrides: codexConfigOverrides,
        codexOptions: codexOptions,
        processEnvironment: effectiveProcessEnvironment,
        hasRetriedInvalidTransport: hasRetriedInvalidTransport,
        hasRetriedExecutableResolution: true,
        timeoutSeconds: timeoutSeconds
      )
    }

    if process.terminationStatus != 0,
      let fallback = codexFallbackContextIfNeeded(
        tool: tool,
        stderr: stderr,
        workingDirectory: workingDirectory,
        hasRetriedInvalidTransport: hasRetriedInvalidTransport)
    {
      print(
        "[ChatCLI] Retrying Codex with temporary CODEX_HOME after invalid transport in \(fallback.brokenConfigURL.path)"
          + (fallback.didCopyAuth ? " (copied auth.json)" : "")
      )
      defer { fallback.cleanup() }
      return try run(
        tool: tool,
        prompt: prompt,
        workingDirectory: workingDirectory,
        imagePaths: imagePaths,
        model: model,
        reasoningEffort: reasoningEffort,
        disableTools: disableTools,
        claudeProfile: claudeProfile,
        claudeSessionMode: claudeSessionMode,
        claudeInlineImages: claudeInlineImages,
        codexResumeSessionId: codexResumeSessionId,
        codexConfigOverrides: codexConfigOverrides,
        codexOptions: codexOptions,
        processEnvironment: fallback.environment,
        hasRetriedInvalidTransport: true,
        hasRetriedExecutableResolution: hasRetriedExecutableResolution,
        timeoutSeconds: timeoutSeconds
      )
    }

    if process.terminationStatus == 127
      || (process.terminationStatus != 0 && stderr.contains("command not found"))
    {
      reportNotFoundAndRefreshShellEnvironment(tool: tool)
      throw NSError(
        domain: "ChatCLI", code: -2,
        userInfo: [
          NSLocalizedDescriptionKey:
            "\(toolName) CLI not found. Please install it and run '\(tool == .codex ? "codex login" : "claude login")' in Terminal."
        ])
    }

    let parsed =
      codexOutput.map { (text: $0.text, usage: $0.usage) }
      ?? parseAssistant(tool: tool, raw: rawOut)
    let duration = finished.timeIntervalSince(started)
    let modelLabel = model ?? "default"
    print("⏱️ [ChatCLI] \(tool.rawValue) \(modelLabel) \(String(format: "%.2f", duration))s")
    return ChatCLIRunResult(
      exitCode: process.terminationStatus, stdout: parsed.text, rawStdout: rawOut, stderr: stderr,
      shellCommand: shellCommand, environmentOverrides: effectiveProcessEnvironment,
      startedAt: started, finishedAt: finished, usage: parsed.usage)
  }
}

private struct ClaudeNonStreamingEvent: Decodable {
  let type: String?
  let result: String?
  let sessionId: String?
  let usage: Usage?

  enum CodingKeys: String, CodingKey {
    case type
    case result
    case sessionId = "session_id"
    case usage
  }

  struct Usage: Decodable {
    let inputTokens: Int?
    let cacheReadInputTokens: Int?
    let cacheCreationInputTokens: Int?
    let outputTokens: Int?

    enum CodingKeys: String, CodingKey {
      case inputTokens = "input_tokens"
      case cacheReadInputTokens = "cache_read_input_tokens"
      case cacheCreationInputTokens = "cache_creation_input_tokens"
      case outputTokens = "output_tokens"
    }
  }
}
