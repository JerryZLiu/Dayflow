//
//  OnboardingPrototypeFlow.swift
//  Dayflow
//

import AVFoundation
import SwiftUI

enum OnboardingPrototypeStep: Int, CaseIterable, Identifiable {
  case introVideo
  case roleSelection
  case preferences
  case chooseProvider
  case placeholder

  var id: Int { rawValue }

  var next: OnboardingPrototypeStep? {
    OnboardingPrototypeStep(rawValue: rawValue + 1)
  }
}

struct OnboardingPrototypeFlow: View {
  @State private var currentStep: OnboardingPrototypeStep

  init(initialStep: OnboardingPrototypeStep = .introVideo) {
    _currentStep = State(initialValue: initialStep)
  }

  var body: some View {
    ZStack {
      Color(red: 0.12, green: 0.12, blue: 0.12)
        .ignoresSafeArea()

      switch currentStep {
      case .introVideo:
        OnboardingPrototypeVideoIntroStep(
          videoName: "DayflowOnboarding",
          onPlaybackCompleted: {
            advance(from: .introVideo)
          }
        )

      case .roleSelection:
        OnboardingPrototypeRoleSelectionStep(
          onContinue: { _ in
            if let nextStep = OnboardingPrototypeStep.roleSelection.next {
              currentStep = nextStep
            }
          }
        )

      case .preferences:
        OnboardingPrototypePreferencesStep(
          onContinue: { _ in
            if let nextStep = OnboardingPrototypeStep.preferences.next {
              currentStep = nextStep
            }
          }
        )

      case .chooseProvider:
        OnboardingPrototypeChooseProviderStep(
          onSelect: { _ in
            if let nextStep = OnboardingPrototypeStep.chooseProvider.next {
              currentStep = nextStep
            }
          }
        )

      case .placeholder:
        OnboardingPrototypePlaceholderStep(
          onReplayVideo: {
            currentStep = .introVideo
          },
          onFinish: {
            advance(from: .placeholder)
          }
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      OnboardingBackdrop()
    }
    .preferredColorScheme(.light)
  }

  private func advance(from step: OnboardingPrototypeStep) {
    if let nextStep = step.next {
      currentStep = nextStep
    }
  }
}

// MARK: - Placeholder Step

private struct OnboardingPrototypePlaceholderStep: View {
  let onReplayVideo: () -> Void
  let onFinish: () -> Void

  var body: some View {
    VStack(spacing: 24) {
      VStack(spacing: 10) {
        Text("Prototype checkpoint")
          .font(.custom("InstrumentSerif-Regular", size: 44))
          .foregroundColor(.black.opacity(0.9))

        Text(
          "The intro video, role-selection screen, and preferences screen are now wired up. We can keep replacing the remaining placeholders step by step without touching production onboarding yet."
        )
        .font(.custom("Figtree", size: 17))
        .foregroundColor(.black.opacity(0.65))
        .multilineTextAlignment(.center)
        .frame(maxWidth: 620)
      }

      HStack(spacing: 16) {
        DayflowSurfaceButton(
          action: onReplayVideo,
          content: {
            Text("Replay video")
              .font(.custom("Figtree", size: 15))
              .fontWeight(.semibold)
          },
          background: .white,
          foreground: Color(red: 0.25, green: 0.17, blue: 0),
          borderColor: Color(hex: "B6B6B6"),
          cornerRadius: 200,
          horizontalPadding: 12,
          verticalPadding: 0,
          minWidth: 170,
          fixedHeight: 36,
          showShadow: false
        )

        DayflowSurfaceButton(
          action: onFinish,
          content: {
            Text("Finish prototype")
              .font(.custom("Figtree", size: 15))
              .fontWeight(.semibold)
          },
          background: Color(hex: "FF9F6F"),
          foreground: .white,
          borderColor: Color(hex: "F4C8B1"),
          cornerRadius: 200,
          horizontalPadding: 28,
          verticalPadding: 14,
          minWidth: 170,
          showOverlayStroke: false,
          innerGlowColor: Color(hex: "FFDCCB").opacity(0.9)
        )
      }
    }
    .padding(.horizontal, 40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

#Preview("Onboarding Prototype") {
  OnboardingPrototypeFlow()
    .frame(
      width: 900, height: 600
    )
}

#Preview("Onboarding Prototype Role Selection") {
  OnboardingPrototypeFlow(initialStep: .roleSelection)
    .frame(width: 1200, height: 800)
}

#Preview("Onboarding Prototype Preferences") {
  OnboardingPrototypeFlow(initialStep: .preferences)
    .frame(width: 1200, height: 800)
}

#Preview("Onboarding Prototype Choose Provider") {
  OnboardingPrototypeFlow(initialStep: .chooseProvider)
    .frame(width: 1200, height: 800)
}

#Preview("Onboarding Prototype Placeholder") {
  OnboardingPrototypeFlow(initialStep: .placeholder)
    .frame(width: 600, height: 400)
}
