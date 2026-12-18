//
//  AntigravityProvider+Text.swift
//  Dayflow
//

import Foundation

extension AntigravityProvider {
  private static let textSystemPrompt =
    "You are Dayflow's assistant. Answer directly using only the provided context. "
    + "NEVER call tools, read or write files, or run commands."

  /// Streams a Dashboard Chat turn via `agy acp --stdio`.
  /// When `sessionId` is supplied, attempts to resume the conversation; cleans up
  /// ephemeral text-only sessions when `persistSession` is false.
  func generateChatStreaming(
    prompt: String,
    sessionId: String? = nil,
    persistSession: Bool = true
  ) -> AsyncThrowingStream<ChatStreamEvent, Error> {
    let model = resolvedModelId
    return AsyncThrowingStream { continuation in
      let task = Task.detached(priority: .userInitiated) {
        var session: AntigravityACPSession?
        do {
          let acpSession = try AntigravityACPSession.start(
            modelId: model,
            systemPromptAppend: Self.textSystemPrompt,
            resumeSessionId: sessionId,
            cleanupSessionOnClose: !persistSession
          )
          session = acpSession
          if let activeId = acpSession.sessionId {
            continuation.yield(.sessionStarted(id: activeId))
          }

          let turn = try acpSession.prompt(prompt) { event in
            continuation.yield(event)
          }
          continuation.yield(.complete(text: turn.text))
          acpSession.close()
          continuation.finish()
        } catch {
          session?.close()
          if !Task.isCancelled {
            continuation.yield(.error(error.localizedDescription))
            continuation.finish(throwing: error)
          } else {
            continuation.finish()
          }
        }
      }
      continuation.onTermination = { _ in
        task.cancel()
      }
    }
  }

  func generateTextStreaming(prompt: String) -> AsyncThrowingStream<String, Error> {
    let stream = generateChatStreaming(prompt: prompt, sessionId: nil, persistSession: false)
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for try await event in stream {
            switch event {
            case .textDelta(let chunk):
              continuation.yield(chunk)
            case .error(let message):
              continuation.finish(
                throwing: NSError(
                  domain: "AntigravityProvider",
                  code: -1,
                  userInfo: [NSLocalizedDescriptionKey: message]
                )
              )
              return
            default:
              break
            }
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in
        task.cancel()
      }
    }
  }

  func generateText(
    prompt: String,
    model overrideModel: String? = nil
  ) async throws -> (text: String, log: LLMCall) {
    let callStart = Date()
    let model = overrideModel ?? resolvedModelId
    let ctx = makeCtx(batchId: nil, operation: "generateText", model: model, startedAt: callStart)

    do {
      let turn = try await runOnUtilityQueue {
        let session = try AntigravityACPSession.start(
          modelId: model,
          systemPromptAppend: Self.textSystemPrompt,
          cleanupSessionOnClose: true
        )
        defer { session.close() }
        return try session.prompt(prompt)
      }

      logSuccess(
        ctx: ctx,
        finishedAt: turn.finishedAt,
        stdout: turn.text,
        stderr: turn.stderr,
        usage: turn.usage
      )
      let log = makeLLMCall(start: callStart, end: turn.finishedAt, input: prompt, output: turn.text)
      if !turn.thinking.isEmpty {
        return ("---THINKING---\n\(turn.thinking)\n---END_THINKING---\n\(turn.text)", log)
      }
      return (turn.text, log)
    } catch {
      logFailure(ctx: ctx, finishedAt: Date(), error: error)
      throw error
    }
  }
}
