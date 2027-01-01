import ComposableArchitecture
import SupacodeRemoteKit
import SwiftUI
import UIKit

/// Fork (remote voice): listens as soon as it opens, shows the words and the
/// project they name, and starts the session.
struct VoiceSessionView: View {
  @Bindable var store: StoreOf<VoiceSessionFeature>
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    NavigationStack {
      Form {
        Section("Project") {
          projectMenu
          ForEach(store.suggestions) { project in
            Button(project.name) { store.send(.projectTapped(project)) }
              .help("Start the session in \(project.name)")
              .accessibilityIdentifier("voice-suggestion-\(project.name)")
          }
        }
        Section {
          transcript
        } header: {
          Text("Message")
        } footer: {
          if let problem = store.problem {
            Label(problem, systemImage: "exclamationmark.triangle")
              .foregroundStyle(.red)
              .accessibilityIdentifier("voice-problem")
          }
        }
      }
      .navigationTitle("New Session")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { toolbar }
      .safeAreaInset(edge: .bottom) { microphoneButton.padding() }
    }
    .interactiveDismissDisabled(!store.transcript.isEmpty)
    .task { store.send(.task) }
    .onChange(of: scenePhase) { _, phase in
      // The microphone goes off with the app; keep what was heard.
      if phase == .background { store.send(.stopTapped) }
    }
    // A long message has pauses the screen would lock in.
    .onChange(of: store.phase == .listening, initial: true) { _, isListening in
      UIApplication.shared.isIdleTimerDisabled = isListening
    }
    .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
  }

  private var projectMenu: some View {
    Menu {
      ForEach(store.projects) { project in
        Button(project.name) { store.send(.projectTapped(project)) }
      }
    } label: {
      LabeledContent("Start in") {
        HStack {
          Text(store.project?.name ?? "Choose")
          Image(systemName: "chevron.up.chevron.down").imageScale(.small)
        }
      }
    }
    .help("Choose the project")
    .accessibilityIdentifier("voice-project")
    .accessibilityValue(store.project?.name ?? "None")
  }

  @ViewBuilder
  private var transcript: some View {
    switch store.phase {
    case .starting, .listening, .finishing:
      Group {
        if store.transcript.isEmpty {
          Text(store.phase == .starting ? "Starting the microphone…" : "Name a project and say what to work on.")
            .foregroundStyle(.secondary)
        } else {
          Text(store.transcript)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("voice-transcript")
    case .stopped, .sending:
      TextField("What should Claude work on?", text: $store.text, axis: .vertical)
        .disabled(store.phase == .sending)
        .accessibilityIdentifier("voice-editor")
    }
  }

  @ToolbarContentBuilder
  private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Close", systemImage: "xmark") { store.send(.closeTapped) }
        .disabled(store.phase == .sending)
        .help("Close; your words are kept for next time")
        .accessibilityIdentifier("voice-close")
    }
    if store.phase == .stopped, !store.text.isEmpty {
      ToolbarItem(placement: .secondaryAction) {
        Button("Start Over", systemImage: "arrow.counterclockwise") { store.send(.startOverTapped) }
          .help("Clear the message and listen again")
      }
    }
    ToolbarItem(placement: .confirmationAction) {
      if store.phase == .sending || store.sendsWhenFinished {
        ProgressView().accessibilityLabel("Starting the session")
      } else {
        Button("Send", systemImage: "arrow.up") { store.send(.sendTapped) }
          .disabled(!store.canSend)
          .help("Start the session with this message")
          .accessibilityIdentifier("voice-send")
      }
    }
  }

  private var microphoneButton: some View {
    let isListening = store.phase == .listening
    return Button {
      store.send(isListening ? .stopTapped : .listenTapped)
    } label: {
      Label(
        isListening ? "Stop" : store.text.isEmpty ? "Listen" : "Keep Talking",
        systemImage: isListening ? "stop.fill" : "mic.fill"
      )
      .symbolEffect(.pulse, isActive: isListening)
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.borderedProminent)
    .controlSize(.large)
    .tint(isListening ? .red : .accentColor)
    .disabled(store.phase != .listening && store.phase != .stopped)
    .help(isListening ? "Stop listening" : "Listen and add to the message")
    .accessibilityIdentifier("voice-microphone")
  }
}
