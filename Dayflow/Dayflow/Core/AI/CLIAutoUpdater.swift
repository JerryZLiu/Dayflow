import Foundation

/// Runs `codex update` / `claude update` on the user's behalf after Dayflow
/// itself updates, so CLI providers don't drift onto stale versions.
/// Best-effort: failures are never shown to the user.
enum CLIAutoUpdater {
  private static let timeout: TimeInterval = 5 * 60

  /// Updates only the CLIs the user has routed as primary or backup provider.
  static func updateProviderCLIs() {
    guard let routing = try? LLMProviderRoutingStore.load() else { return }
    let providers = [routing.primary, routing.secondary]
    let tools = [ChatCLITool.codex, ChatCLITool.claude].filter {
      providers.contains($0.providerID)
    }
    guard !tools.isEmpty else { return }

    Task.detached(priority: .utility) {
      for tool in tools {
        update(tool)
      }
    }
  }

  private static func update(_ tool: ChatCLITool) {
    guard installedVersion(of: tool) != nil else { return }
    // Codex bundled inside Codex.app / ChatGPT.app is updated by that app.
    guard let command = updateCommand(for: tool) else { return }

    _ = LoginShellRunner.run(command, timeout: timeout)
  }

  private static func updateCommand(for tool: ChatCLITool) -> String? {
    switch tool {
    case .claude:
      return "claude update"
    case .codex:
      guard let codex = CodexExecutableResolver.shared.resolve(), codex.source == .path else {
        return nil
      }
      return "\(LoginShellRunner.shellEscape(codex.executableURL.path)) update"
    }
  }

  private static func installedVersion(of tool: ChatCLITool) -> String? {
    switch tool {
    case .claude:
      return LoginShellRunner.version(of: "claude")
    case .codex:
      // Drop the cached resolution so the post-update probe sees the new binary.
      CodexExecutableResolver.shared.invalidate()
      return CodexExecutableResolver.shared.resolve()?.version
    }
  }
}
