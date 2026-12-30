import AppKit
import Foundation
import SwiftUI

struct LLMProviderSetupView: View {
  let providerType: LLMProviderID
  let onBack: () -> Void
  /// Called with the provider that was actually configured — this can differ from
  /// `providerType` when the user switches CLI tools on the detection step.
  let onComplete: (LLMProviderID) -> Bool

  /// The provider currently being configured. Starts as `providerType` but follows
  /// the user's CLI tool selection (ChatGPT ↔ Claude) during setup.
  var effectiveProviderType: LLMProviderID {
    setupState.configuredProviderID ?? providerType
  }

  var headerTitle: String {
    switch effectiveProviderType {
    case .local:
      return String(localized: "Use local AI")
    case .chatGPT:
      return String(localized: "Connect ChatGPT")
    case .claude:
      return String(localized: "Connect Claude")
    case .openAICompatible:
      return String(localized: "Connect an AI endpoint")
    case .copilot:
      return String(localized: "Connect GitHub Copilot")
    case .gemini:
      return String(localized: "Gemini")
    case .dayflow:
      return String(localized: "Dayflow Pro")
    }
  }

  // Layout constants (Figma "Edits after first implementation" LLM1–LLM4)
  let sidebarWidth: CGFloat = 190
  let fixedOffset: CGFloat = 42
  let contentGap: CGFloat = 76

  @StateObject var setupState = ProviderSetupState()
  @State var sidebarOpacity: Double = 0
  @State var contentOpacity: Double = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Header with Back button and Title on same line
      HStack(alignment: .center, spacing: contentGap) {
        // Back button container matching sidebar width
        HStack {
          Button(action: handleBack) {
            HStack(spacing: 8) {
              Image(systemName: "chevron.left")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Color(hex: "634342"))
                .frame(width: 20, height: 20, alignment: .center)

              Text("Back")
                .font(.custom("Figtree", size: 16))
                .fontWeight(.medium)
                .foregroundColor(Color(hex: "634342"))
            }
          }
          .buttonStyle(DayflowPressScaleButtonStyle(pressedScale: 0.97))
          .padding(.leading, 7)
          .pointingHandCursor()

          Spacer()
        }
        .frame(width: sidebarWidth)

        // Title in the content area
        HStack {
          Text(headerTitle)
            .font(.custom("Figtree", size: 28))
            .fontWeight(.semibold)
            .foregroundColor(Color(hex: "333333"))

          Spacer()
        }
      }
      .padding(.leading, fixedOffset)
      .padding(.top, 30)
      .padding(.bottom, 24)

      // Main content area with sidebar and content
      HStack(alignment: .top, spacing: contentGap) {
        // Sidebar - fixed width 250px
        VStack(alignment: .leading, spacing: 0) {
          // A single step needs no list of steps.
          if setupState.steps.count > 1 {
            SetupSidebarView(
              steps: setupState.steps,
              currentStepId: setupState.currentStep.id,
              onStepSelected: { setupState.navigateToStep($0) },
              isStepReachable: { setupState.isStepReachable($0) }
            )
          }
          Spacer()
        }
        .frame(width: sidebarWidth)
        .opacity(sidebarOpacity)

        // Content area - wrapped in VStack to match sidebar alignment
        VStack(alignment: .leading, spacing: 0) {
          currentStepContent
            .frame(maxWidth: 638, alignment: .leading)
          Spacer()
        }
        .opacity(contentOpacity)
        .textSelection(.enabled)
      }
      .padding(.leading, fixedOffset)
      // Same right margin as the Next button, so cards never touch the window edge.
      .padding(.trailing, 40)

      Spacer()  // Push everything to top
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Next / Complete setup always pinned to the bottom-right corner
    .overlay(alignment: .bottomTrailing) {
      nextButton
        .padding(.trailing, 40)
        .padding(.bottom, 38)
        .opacity(contentOpacity)
    }
    .onAppear {
      setupState.configureSteps(for: providerType)
      animateAppearance()
    }
    .preferredColorScheme(.light)
    .alert(
      "Couldn't finish setup",
      isPresented: Binding(
        get: { setupState.saveErrorMessage != nil },
        set: { isPresented in
          if !isPresented {
            setupState.saveErrorMessage = nil
          }
        }
      )
    ) {
      Button("OK", role: .cancel) {
        setupState.saveErrorMessage = nil
      }
    } message: {
      Text(setupState.saveErrorMessage ?? String(localized: "Please try again."))
    }
  }

  var nextButtonText: String {
    if ["verify", "test"].contains(setupState.currentStep.id) && !setupState.testSuccessful {
      return String(localized: "Test Required")
    }
    return String(localized: "Next")
  }

  @ViewBuilder
  var nextButton: some View {
    if setupState.isLastStep {
      DayflowSurfaceButton(
        action: completeSetup,
        content: {
          Text("Complete setup").font(.custom("Figtree", size: 16)).fontWeight(.medium)
        },
        background: Color(hex: "FF9F6F"),
        foreground: .white,
        borderColor: Color(hex: "F4C8B1"),
        cornerRadius: 200,
        horizontalPadding: 40,
        verticalPadding: 16,
        showOverlayStroke: false,
        innerGlowColor: Color(hex: "FFDCCB").opacity(0.9)
      )
      .disabled(!setupState.canContinue)
      .opacity(!setupState.canContinue ? 0.5 : 1.0)
    } else {
      DayflowSurfaceButton(
        action: handleContinue,
        content: {
          HStack(spacing: 4) {
            Text(nextButtonText).font(.custom("Figtree", size: 16)).fontWeight(.medium)
            if !["verify", "test"].contains(setupState.currentStep.id) || setupState.testSuccessful
            {
              Image(systemName: "chevron.right")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 20, height: 20)
            }
          }
          .padding(.leading, 6)
        },
        background: Color(hex: "FF9F6F"),
        foreground: .white,
        borderColor: Color(hex: "F4C8B1"),
        cornerRadius: 200,
        horizontalPadding: 40,
        verticalPadding: 16,
        showOverlayStroke: false,
        innerGlowColor: Color(hex: "FFDCCB").opacity(0.9)
      )
      .disabled(!setupState.canContinue)
      .opacity(!setupState.canContinue ? 0.5 : 1.0)
    }
  }

  @ViewBuilder
  var currentStepContent: some View {
    let step = setupState.currentStep

    switch step.contentType {
    case .localChoice:
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 8) {
          Text("Choose your local AI engine")
            .font(.custom("Figtree", size: 24))
            .fontWeight(.semibold)
            .foregroundColor(Color(hex: "333333"))
          Text(
            "For local use, LM Studio is the most reliable; Ollama has a known thinking bug in onboarding (can't turn thinking off) and performance is unreliable."
          )
          .font(.custom("Figtree", size: 14))
          .foregroundColor(Color(hex: "333333"))
        }
        HStack(alignment: .center, spacing: 12) {
          DayflowSurfaceButton(
            action: {
              setupState.selectEngine(.lmstudio)
              openLMStudioDownload()
            },
            content: {
              AsyncImage(
                url: URL(
                  string:
                    "https://lmstudio.ai/_next/image?url=%2F_next%2Fstatic%2Fmedia%2Flmstudio-app-logo.11b4d746.webp&w=96&q=75"
                )
              ) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit()
                case .failure(_):
                  Image(systemName: "desktopcomputer").resizable().scaledToFit().foregroundColor(
                    .white.opacity(0.6))
                case .empty: ProgressView().scaleEffect(0.7)
                @unknown default: EmptyView()
                }
              }
              .frame(width: 18, height: 18)
              Text("Download LM Studio")
                .font(.custom("Figtree", size: 14))
                .fontWeight(.semibold)
            },
            background: Color(hex: "FF9F6F"),
            foreground: .white,
            borderColor: Color(hex: "F4C8B1"),
            cornerRadius: 200,
            showOverlayStroke: false,
            innerGlowColor: Color(hex: "FFDCCB").opacity(0.9)
          )
        }
        Text(
          "Already have a local server? Make sure it’s OpenAI-compatible. You can set a custom base URL in the next step."
        )
        .font(.custom("Figtree", size: 13))
        .foregroundColor(Color(hex: "333333"))
      }
    case .localModelInstall:
      VStack(alignment: .leading, spacing: 16) {
        Text("Install Qwen3-VL 4B")
          .font(.custom("Figtree", size: 24))
          .fontWeight(.semibold)
          .foregroundColor(Color(hex: "333333"))
        if setupState.localEngine == .ollama {
          Text("After installing Ollama, run this in your terminal to download the model (≈5GB):")
            .font(.custom("Figtree", size: 14))
            .foregroundColor(Color(hex: "333333"))
          TerminalCommandView(
            title: String(localized: "Run this command:"),
            subtitle: String(localized: "Downloads Qwen3 Vision 4B for Ollama"),
            command: "ollama pull qwen3-vl:4b"
          )
        } else if setupState.localEngine == .lmstudio {
          VStack(alignment: .leading, spacing: 16) {
            Text("After installing LM Studio, download the recommended model:")
              .font(.custom("Figtree", size: 14))
              .foregroundColor(Color(hex: "333333"))

            DayflowSurfaceButton(
              action: openLMStudioModelDownload,
              content: {
                HStack(spacing: 8) {
                  Image(systemName: "arrow.down.circle.fill").font(.system(size: 14))
                  Text("Download Qwen3-VL 4B in LM Studio").font(.custom("Figtree", size: 14))
                    .fontWeight(.semibold)
                }
              },
              background: Color(hex: "FF9F6F"),
              foreground: .white,
              borderColor: Color(hex: "F4C8B1"),
              cornerRadius: 200,
              horizontalPadding: 24,
              verticalPadding: 12,
              showOverlayStroke: false,
              innerGlowColor: Color(hex: "FFDCCB").opacity(0.9)
            )

            VStack(alignment: .leading, spacing: 6) {
              Text("This will open LM Studio and prompt you to download the model (≈3GB).")
                .font(.custom("Figtree", size: 13))
                .foregroundColor(Color(hex: "333333"))

              Text(
                "Once downloaded, turn on 'Local Server' in LM Studio (default http://localhost:1234)"
              )
              .font(.custom("Figtree", size: 13))
              .foregroundColor(Color(hex: "333333"))
            }
            .padding(.top, 4)

            // Fallback manual instructions
            VStack(alignment: .leading, spacing: 4) {
              Text("Manual setup:")
                .font(.custom("Figtree", size: 12))
                .fontWeight(.semibold)
                .foregroundColor(Color(hex: "727272"))
              Text("1. Open LM Studio → Models tab")
                .font(.custom("Figtree", size: 12))
                .foregroundColor(Color(hex: "727272"))
              Text("2. Search for 'Qwen3-VL-4B' and install the Instruct variant")
                .font(.custom("Figtree", size: 12))
                .foregroundColor(Color(hex: "727272"))
            }
            .padding(.top, 8)
          }
        } else {
          VStack(alignment: .leading, spacing: 8) {
            Text("Use any OpenAI-compatible VLM")
              .font(.custom("Figtree", size: 16))
              .fontWeight(.semibold)
              .foregroundColor(Color(hex: "333333"))
            Text(
              "Make sure your server exposes the OpenAI Chat Completions API and has Qwen3-VL 4B (or Qwen2.5-VL 3B if you need the legacy model) installed."
            )
            .font(.custom("Figtree", size: 14))
            .foregroundColor(Color(hex: "333333"))
          }
        }
      }
    case .terminalCommand(let command):
      VStack(alignment: .leading, spacing: 24) {
        TerminalCommandView(
          title: String(localized: "Terminal command:"),
          subtitle: String(localized: "Copy the code below and try running it in your terminal"),
          command: command
        )

      }

    case .geminiKeySetup:
      ScrollView(.vertical, showsIndicators: true) {
        VStack(alignment: .leading, spacing: 28) {
          geminiKeyInstructions
          geminiKeyInput
          TestConnectionView(
            apiKey: setupState.apiKey,
            model: setupState.geminiModel,
            onTestComplete: { success in
              setupState.hasTestedConnection = true
              setupState.testSuccessful = success
            },
            checksAutomatically: true
          )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 6)
        // Room above the pinned Next button.
        .padding(.bottom, 90)
      }

    case .modelDownload(let command):
      VStack(alignment: .leading, spacing: 24) {
        VStack(alignment: .leading, spacing: 8) {
          Text("Download the AI model")
            .font(.custom("Figtree", size: 24))
            .fontWeight(.semibold)
            .foregroundColor(Color(hex: "333333"))

          Text("This model enables Dayflow to understand what's on your screen")
            .font(.custom("Figtree", size: 14))
            .foregroundColor(Color(hex: "333333"))
        }

        TerminalCommandView(
          title: String(localized: "Run this command:"),
          subtitle:
            String(
              localized:
                "This will download the \(LocalModelPreset.qwen3VL4B.displayName) model (about 5GB)"
            ),
          command: command
        )

      }

    case .information(let title, let description):
      VStack(alignment: .leading, spacing: 24) {
        VStack(alignment: .leading, spacing: 12) {
          if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(title)
              .font(.custom("Figtree", size: 24))
              .fontWeight(.semibold)
              .foregroundColor(Color(hex: "333333"))
          }
          if !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(description)
              .font(.custom("Figtree", size: 16))
              .foregroundColor(Color(hex: "333333"))
              .fixedSize(horizontal: false, vertical: true)
              .multilineTextAlignment(.leading)
              .lineLimit(nil)
              .frame(maxWidth: 500, alignment: .leading)
            // Additional guidance for the local intro step only
            if step.id == "intro" && providerType == .local {
              Text(
                "Advanced users can pick any **vision-capable** LLM, but we strongly recommend using Qwen3-VL 4B based on our internal benchmarks."
              )
              .font(.custom("Figtree", size: 16))
              .foregroundColor(Color(hex: "333333"))
              .fixedSize(horizontal: false, vertical: true)
              .multilineTextAlignment(.leading)
              .frame(maxWidth: 500, alignment: .leading)
            }
          }
        }

        // Content area scrolls if needed; Next stays visible below
        ScrollView(.vertical, showsIndicators: true) {
          VStack(alignment: .leading, spacing: 16) {
            if ["verify", "test"].contains(step.id) {
              if providerType == .chatGPT || providerType == .claude {
                ChatCLITestView(
                  selectedTool: setupState.preferredCLITool,
                  onTestComplete: { success in
                    setupState.hasTestedConnection = true
                    setupState.testSuccessful = success
                  },
                  usesOnboardingStyle: true
                )
              } else if providerType == .copilot {
                CopilotSetupTestView(
                  modelID: $setupState.copilotModelID,
                  onTestComplete: { success in
                    setupState.hasTestedConnection = true
                    setupState.testSuccessful = success
                  }
                )
                .onChange(of: setupState.copilotModelID) {
                  setupState.hasTestedConnection = false
                  setupState.testSuccessful = false
                }
              } else if providerType == .openAICompatible {
                VStack(alignment: .leading, spacing: 12) {
                  Picker("Endpoint", selection: $setupState.openAICompatiblePreset) {
                    Text("OpenRouter").tag(OpenAICompatiblePreset.openRouter)
                    Text("Custom").tag(OpenAICompatiblePreset.custom)
                  }
                  .pickerStyle(.segmented)
                  .frame(maxWidth: 380)
                  .onChange(of: setupState.openAICompatiblePreset) { _, preset in
                    if preset == .openRouter {
                      setupState.openAICompatibleBaseURL =
                        OpenAICompatibleConfiguration.openRouterBaseURL
                    }
                    setupState.hasTestedConnection = false
                    setupState.testSuccessful = false
                  }

                  Toggle(
                    "Omit temperature",
                    isOn: $setupState.openAICompatibleOmitTemperature
                  )
                  .toggleStyle(.switch)
                  .help(
                    "Let the endpoint use its default temperature. Enable this for reasoning models or providers that reject sampling parameters."
                  )
                  .onChange(of: setupState.openAICompatibleOmitTemperature) {
                    setupState.hasTestedConnection = false
                    setupState.testSuccessful = false
                  }

                  Picker("API", selection: $setupState.openAICompatibleAPIStyle) {
                    Text("Chat Completions").tag(OpenAICompatibleAPIStyle.chatCompletions)
                    Text("Responses").tag(OpenAICompatibleAPIStyle.responses)
                  }
                  .pickerStyle(.segmented)
                  .frame(maxWidth: 380)
                  .help(
                    String(
                      localized:
                        "Use Responses for gateways or reasoning models that only support /v1/responses."
                    )
                  )
                  .onChange(of: setupState.openAICompatibleAPIStyle) {
                    setupState.hasTestedConnection = false
                    setupState.testSuccessful = false
                  }

                  LocalLLMTestView(
                    baseURL: $setupState.openAICompatibleBaseURL,
                    modelId: $setupState.openAICompatibleModelID,
                    apiKey: $setupState.openAICompatibleAPIKey,
                    engine: .custom,
                    buttonLabel: String(localized: "Test endpoint"),
                    basePlaceholder: OpenAICompatibleConfiguration.openRouterBaseURL,
                    modelPlaceholder: "openai/gpt-5.6-sol",
                    credentialStorageDescription:
                      String(
                        localized:
                          "Stored safely in Keychain and sent only to this endpoint as a Bearer token."
                      ),
                    requiresMeaningfulResponse: true,
                    enforcesLocalLatencyLimit: false,
                    apiStyle: setupState.openAICompatibleAPIStyle,
                    onTestComplete: { success in
                      setupState.hasTestedConnection = true
                      setupState.testSuccessful = success
                    }
                  )
                  .onChange(of: setupState.openAICompatibleBaseURL) {
                    setupState.hasTestedConnection = false
                    setupState.testSuccessful = false
                  }
                  .onChange(of: setupState.openAICompatibleModelID) {
                    setupState.hasTestedConnection = false
                    setupState.testSuccessful = false
                  }
                  .onChange(of: setupState.openAICompatibleAPIKey) {
                    setupState.hasTestedConnection = false
                    setupState.testSuccessful = false
                  }
                }
              } else {
                // Engine selection: LM Studio or Custom
                VStack(alignment: .leading, spacing: 12) {
                  Text("Which tool are you using?")
                    .font(.custom("Figtree", size: 14))
                    .foregroundColor(Color(hex: "333333"))
                  Picker("Engine", selection: $setupState.localEngine) {
                    Text("LM Studio").tag(LocalEngine.lmstudio)
                    Text("Custom model").tag(LocalEngine.custom)
                  }
                  .pickerStyle(.segmented)
                  .frame(maxWidth: 380)
                }
                .onChange(of: setupState.localEngine) { _, newValue in
                  setupState.selectEngine(newValue)
                }

                LocalLLMTestView(
                  baseURL: $setupState.localBaseURL,
                  modelId: $setupState.localModelId,
                  apiKey: $setupState.localAPIKey,
                  engine: setupState.localEngine,
                  showInputs: setupState.localEngine == .custom,
                  onTestComplete: { success in
                    setupState.hasTestedConnection = true
                    setupState.testSuccessful = success
                  }
                )
                .onChange(of: setupState.localBaseURL) {
                  setupState.hasTestedConnection = false
                  setupState.testSuccessful = false
                }
                .onChange(of: setupState.localModelId) {
                  setupState.hasTestedConnection = false
                  setupState.testSuccessful = false
                }
                .onChange(of: setupState.localAPIKey) {
                  setupState.hasTestedConnection = false
                  setupState.testSuccessful = false
                }

                if !setupState.testSuccessful {
                  finishLocalSetupLaterOption
                }
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(6)
        }
        .frame(maxHeight: 420)

      }

    case .cliDetection:
      ChatCLIDetectionStepView(
        codexStatus: setupState.codexCLIStatus,
        codexReport: setupState.codexCLIReport,
        claudeStatus: setupState.claudeCLIStatus,
        claudeReport: setupState.claudeCLIReport,
        isChecking: setupState.isCheckingCLIStatus,
        onRetry: { setupState.refreshCLIStatuses() },
        onInstall: { tool in openChatCLIInstallPage(for: tool) },
        selectedTool: setupState.preferredCLITool,
        onSelectTool: { tool in setupState.selectPreferredCLITool(tool) }
      )
      .onAppear {
        setupState.ensureCLICheckStarted()
      }
      // People install the CLI in Terminal or a browser, then come back. Check again then, so
      // they don't have to press Check themselves.
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        setupState.recheckCLIsAfterReturningToDayflow()
      }
    }
  }

  /// The model is a multi-gigabyte download, and people who sat waiting for it often left. This
  /// lets them finish now: Dayflow records in the meantime, holds those recordings while the
  /// local server can't be reached, and makes the timeline once it's up.
  var finishLocalSetupLaterOption: some View {
    let engineName =
      setupState.localEngine == .lmstudio
      ? String(localized: "LM Studio") : String(localized: "your local server")
    return VStack(alignment: .leading, spacing: 8) {
      Text("Model still downloading?")
        .font(.custom("Figtree", size: 14))
        .fontWeight(.semibold)
        .foregroundColor(Color(hex: "333333"))
      Text(
        "You can finish setup now. Dayflow starts recording right away and makes your timeline once \(engineName) is running with the model."
      )
      .font(.custom("Figtree", size: 13))
      .foregroundColor(Color(hex: "727272"))
      .fixedSize(horizontal: false, vertical: true)
      Button(action: finishLocalSetupBeforeTest) {
        Text("Finish setup and connect later")
          .font(.custom("Figtree", size: 13))
          .fontWeight(.semibold)
          .foregroundColor(Color(red: 1, green: 0.42, blue: 0.02))
          .underline()
      }
      .buttonStyle(.plain)
      .pointingHandCursor()
    }
    .padding(.top, 8)
  }

  func finishLocalSetupBeforeTest() {
    AnalyticsService.shared.capture(
      "local_setup_finished_before_test",
      [
        "engine": setupState.localEngine.rawValue,
        "model": setupState.localModelId,
        "had_tested": setupState.hasTestedConnection,
      ])
    completeSetup(allowUntested: true)
  }

  /// Where to get a Gemini key, shown above the key field.
  var geminiKeyInstructions: some View {
    VStack(alignment: .leading, spacing: 24) {
      VStack(alignment: .leading, spacing: 8) {
        Text("Get your Gemini API key")
          .font(.custom("Figtree", size: 24))
          .fontWeight(.semibold)
          .foregroundColor(Color(hex: "333333"))

        Text(
          "Gemini's free tier lets you run Dayflow for free. All you need is a Google account, no credit card required."
        )
        .font(.custom("Figtree", size: 14))
        .foregroundColor(Color(hex: "333333"))
      }

      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top, spacing: 12) {
          Text("1.")
            .font(.custom("Figtree", size: 14))
            .foregroundColor(Color(hex: "333333"))
            .frame(width: 20, alignment: .leading)

          Button(action: openGoogleAIStudio) {
            Text("Open Google AI Studio ")
              .font(.custom("Figtree", size: 14))
              .foregroundColor(Color(hex: "333333"))
              + Text("(aistudio.google.com/apikey)")
              .font(.custom("Figtree", size: 14))
              .foregroundColor(Color(red: 1, green: 0.42, blue: 0.02))
              .underline()
          }
          .buttonStyle(.plain)
          .pointingHandCursor()
        }

        HStack(alignment: .top, spacing: 12) {
          Text("2.")
            .font(.custom("Figtree", size: 14))
            .foregroundColor(Color(hex: "333333"))
            .frame(width: 20, alignment: .leading)

          Text(
            "Sign in with your Google account and click \"Create API key\". If it's your first time in AI Studio, accept the terms and it makes a key for you."
          )
          .fixedSize(horizontal: false, vertical: true)
          .font(.custom("Figtree", size: 14))
          .foregroundColor(Color(hex: "333333"))
        }

        HStack(alignment: .top, spacing: 12) {
          Text("3.")
            .font(.custom("Figtree", size: 14))
            .foregroundColor(Color(hex: "333333"))
            .frame(width: 20, alignment: .leading)

          Text("Copy the key and paste it below")
            .font(.custom("Figtree", size: 14))
            .foregroundColor(Color(hex: "333333"))
        }
      }
    }
  }

  var geminiKeyInput: some View {
    VStack(alignment: .leading, spacing: 24) {
      APIKeyInputView(
        apiKey: $setupState.apiKey,
        title: String(localized: "Enter your API key:"),
        subtitle: String(localized: "Paste your Gemini API key below"),
        placeholder: "AQ...",
        onValidate: { key in
          key.components(separatedBy: .whitespacesAndNewlines).joined().count > 10
        }
      )
      .onChange(of: setupState.apiKey) { _, _ in
        setupState.clearGeminiAPIKeySaveError()
        setupState.hasTestedConnection = false
        setupState.testSuccessful = false
      }

      if let message = setupState.geminiAPIKeySaveError {
        HStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .foregroundColor(Color(hex: "E91515"))

          Text(message)
            .font(.custom("Figtree", size: 13))
            .foregroundColor(Color(hex: "E91515"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
          RoundedRectangle(cornerRadius: 4)
            .fill(Color(hex: "E91515").opacity(0.1))
        )
        .overlay(
          RoundedRectangle(cornerRadius: 4)
            .stroke(Color(hex: "E91515").opacity(0.3), lineWidth: 1)
        )
      }

      VStack(alignment: .leading, spacing: 12) {
        Text(
          "Choose your Gemini model. We recommend 4 Hydrogen, with the Flash models available as fallbacks."
        )
        .font(.custom("Figtree", size: 16))
        .fontWeight(.semibold)
        .foregroundColor(Color(hex: "333333"))

        Picker("Gemini model", selection: $setupState.geminiModel) {
          ForEach(GeminiModel.allCases, id: \.self) { model in
            Text(model.shortLabel).tag(model)
          }
        }
        .pickerStyle(.segmented)

        Text(GeminiModelPreference(primary: setupState.geminiModel).fallbackSummary)
          .font(.custom("Figtree", size: 13))
          .foregroundColor(Color(hex: "727272"))
      }
      .onChange(of: setupState.geminiModel) {
        setupState.persistGeminiModelSelection(source: "onboarding_picker")
      }

    }
  }

  func handleBack() {
    if setupState.currentStepIndex == 0 {
      onBack()
    } else {
      setupState.goBack()
    }
  }

  func handleContinue() {
    if setupState.isLastStep {
      completeSetup()
    } else {
      setupState.markCurrentStepCompleted()
      setupState.goNext()
    }
  }

  @discardableResult
  func saveConfiguration(allowUntested: Bool = false) -> Bool {
    setupState.saveErrorMessage = nil
    // Only Local AI can be saved before its test passes, while the model downloads.
    guard setupState.testSuccessful || (allowUntested && providerType == .local) else {
      setupState.saveErrorMessage = String(
        localized: "Test this provider successfully before completing setup.")
      return false
    }

    // Save API key to keychain for Gemini
    if providerType == .gemini {
      let cleanedKey = setupState.apiKey.components(separatedBy: .whitespacesAndNewlines).joined()
      if !cleanedKey.isEmpty {
        guard KeychainManager.shared.store(cleanedKey, for: "gemini") else {
          let message =
            String(
              localized:
                "Couldn't save your API key to Keychain. Please unlock Keychain and try again.")
          setupState.geminiAPIKeySaveError = message
          setupState.saveErrorMessage = message
          return false
        }
      }
      GeminiModelPreference(primary: setupState.geminiModel).save()
    }

    // Save local endpoint for local engine selection
    if providerType == .local {
      persistLocalSettings()
    }

    if providerType == .copilot {
      guard CopilotPreferences.save(modelID: setupState.copilotModelID) else {
        setupState.saveErrorMessage = String(
          localized: "Dayflow couldn't save the GitHub Copilot model. Please try again.")
        return false
      }
    }

    if providerType == .openAICompatible {
      guard persistOpenAICompatibleSettings() else {
        setupState.saveErrorMessage =
          String(
            localized:
              "Dayflow couldn't save this endpoint configuration. Your previous configuration is still active."
          )
        return false
      }
    }

    do {
      try LLMProviderSetupPreferences.markComplete(effectiveProviderType)
      return true
    } catch {
      setupState.saveErrorMessage =
        String(localized: "Dayflow couldn't finish saving this provider. Please try again.")
      return false
    }
  }

  func completeSetup() {
    completeSetup(allowUntested: false)
  }

  func completeSetup(allowUntested: Bool) {
    guard saveConfiguration(allowUntested: allowUntested) else { return }
    guard onComplete(effectiveProviderType) else {
      setupState.saveErrorMessage =
        String(
          localized:
            "The provider is configured, but Dayflow couldn't update your routing. Your previous selection is still active."
        )
      return
    }
  }

  func persistLocalSettings() {
    let endpoint = setupState.localBaseURL
    UserDefaults.standard.set(setupState.localModelId, forKey: "llmLocalModelId")
    LocalModelPreferences.syncPreset(for: setupState.localEngine, modelId: setupState.localModelId)
    // Store local engine selection for header/model defaults
    UserDefaults.standard.set(setupState.localEngine.rawValue, forKey: "llmLocalEngine")
    // Also store the endpoint explicitly for other parts of the app if needed
    UserDefaults.standard.set(endpoint, forKey: "llmLocalBaseURL")
    persistLocalAPIKey(setupState.localAPIKey)
  }

  func persistOpenAICompatibleSettings() -> Bool {
    let configuration = OpenAICompatibleConfiguration(
      preset: setupState.openAICompatiblePreset,
      baseURL: setupState.openAICompatibleBaseURL,
      modelID: setupState.openAICompatibleModelID,
      omitTemperature: setupState.openAICompatibleOmitTemperature,
      apiStyle: setupState.openAICompatibleAPIStyle
    )
    guard configuration.isComplete else { return false }

    let key = setupState.openAICompatibleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let previousKey = KeychainManager.shared.retrieve(
      for: OpenAICompatiblePreferences.keychainProvider)
    if key.isEmpty {
      guard KeychainManager.shared.delete(for: OpenAICompatiblePreferences.keychainProvider) else {
        return false
      }
    } else if !KeychainManager.shared.store(
      key,
      for: OpenAICompatiblePreferences.keychainProvider
    ) {
      return false
    }

    guard OpenAICompatiblePreferences.save(configuration) else {
      if let previousKey {
        _ = KeychainManager.shared.store(
          previousKey,
          for: OpenAICompatiblePreferences.keychainProvider
        )
      } else {
        _ = KeychainManager.shared.delete(for: OpenAICompatiblePreferences.keychainProvider)
      }
      return false
    }
    return true
  }

  func persistLocalAPIKey(_ value: String) {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      UserDefaults.standard.removeObject(forKey: "llmLocalAPIKey")
    } else {
      UserDefaults.standard.set(trimmed, forKey: "llmLocalAPIKey")
    }
  }

  func openGoogleAIStudio() {
    if let url = URL(string: "https://aistudio.google.com/apikey") {
      NSWorkspace.shared.open(url)
    }
  }

  func openLMStudioDownload() {
    if let url = URL(string: "https://lmstudio.ai/") {
      NSWorkspace.shared.open(url)
    }
  }

  func openLMStudioModelDownload() {
    if let url = URL(
      string: "https://model.lmstudio.ai/download/lmstudio-community/Qwen3-VL-4B-Instruct-GGUF")
    {
      NSWorkspace.shared.open(url)
    }
  }

  func openChatCLIInstallPage(for tool: CLITool) {
    guard let url = tool.installURL else { return }
    NSWorkspace.shared.open(url)
  }

  func animateAppearance() {
    withAnimation(.easeOut(duration: 0.4)) {
      sidebarOpacity = 1
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
      withAnimation(.easeOut(duration: 0.4)) {
        contentOpacity = 1
      }
    }
  }
}
