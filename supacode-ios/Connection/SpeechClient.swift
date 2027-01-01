import AVFoundation
import ConcurrencyExtras
import Dependencies
import Speech

/// Fork (remote voice): dictation for the voice screen, transcribed on the device.
struct SpeechClient: Sendable {
  enum Event: Equatable, Sendable {
    /// The microphone is on.
    case listening
    /// A first reading of the current phrase; replaces the previous one.
    case partial(String)
    /// The phrase's last reading.
    case final(String)
  }

  /// Runs through pauses until `stop`, an interruption, or cancellation.
  /// `vocabulary` holds unusual words to expect, such as project names.
  var listen: @Sendable (_ vocabulary: [String]) -> AsyncThrowingStream<Event, any Error>
  /// Turns the microphone off; the last words still arrive before the stream ends.
  var stop: @Sendable () async -> Void
}

enum SpeechProblem: LocalizedError {
  case microphoneOff
  case unavailable

  var errorDescription: String? {
    switch self {
    case .microphoneOff: "Turn on the microphone for Supacode Remote in Settings, or type your message."
    case .unavailable: "Dictation isn't available on this device. You can type your message."
    }
  }
}

extension SpeechClient: DependencyKey {
  static let liveValue: SpeechClient = {
    let input = LockIsolated<AsyncStream<AnalyzerInput>.Continuation?>(nil)
    return SpeechClient(
      listen: { vocabulary in
        AsyncThrowingStream { events in
          let task = Task {
            do {
              try await transcribe(vocabulary: vocabulary, input: input, events: events)
              events.finish()
            } catch {
              events.finish(throwing: error)
            }
          }
          events.onTermination = { _ in task.cancel() }
        }
      },
      stop: { input.value?.finish() }
    )
  }()

  static let testValue = SpeechClient(listen: { _ in .finished() }, stop: {})

  private static func transcribe(
    vocabulary: [String],
    input: LockIsolated<AsyncStream<AnalyzerInput>.Continuation?>,
    events: AsyncThrowingStream<Event, any Error>.Continuation
  ) async throws {
    guard await AVAudioApplication.requestRecordPermission() else { throw SpeechProblem.microphoneOff }
    guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: .current) else {
      throw SpeechProblem.unavailable
    }
    let transcriber = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
    if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
      try await download.downloadAndInstall()
    }
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
      throw SpeechProblem.unavailable
    }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let context = AnalysisContext()
    context.contextualStrings[.general] = vocabulary
    try await analyzer.setContext(context)
    try await analyzer.prepareToAnalyze(in: format)

    let (inputs, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let microphone = try Microphone(format: format, input: continuation)
    input.setValue(continuation)
    defer {
      microphone.stop()
      input.setValue(nil)
    }
    try Task.checkCancellation()
    try microphone.start()
    events.yield(.listening)

    async let results: Void = {
      for try await result in transcriber.results {
        let text = String(result.text.characters)
        events.yield(result.isFinal ? .final(text) : .partial(text))
      }
    }()
    let end = try await analyzer.analyzeSequence(inputs)
    microphone.stop()
    if let end, !Task.isCancelled {
      try await analyzer.finalizeAndFinish(through: end)
    } else {
      await analyzer.cancelAndFinishNow()
    }
    try await results
  }
}

extension DependencyValues {
  var speechClient: SpeechClient {
    get { self[SpeechClient.self] }
    set { self[SpeechClient.self] = newValue }
  }
}

/// The microphone, converted to what the transcriber reads. `@unchecked`: the
/// converter is only touched by the audio thread's tap; the rest is set up once.
private final class Microphone: @unchecked Sendable {
  private let engine = AVAudioEngine()
  private let converter: AVAudioConverter
  private let format: AVAudioFormat
  private let input: AsyncStream<AnalyzerInput>.Continuation
  private var observers: [any NSObjectProtocol] = []

  init(format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation) throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .default, options: [.duckOthers, .allowBluetoothHFP])
    try session.setActive(true, options: .notifyOthersOnDeactivation)
    let source = engine.inputNode.outputFormat(forBus: 0)
    guard source.sampleRate > 0, let converter = AVAudioConverter(from: source, to: format) else {
      throw SpeechProblem.unavailable
    }
    self.converter = converter
    self.format = format
    self.input = input
    engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: source) { [weak self] buffer, _ in
      self?.convert(buffer)
    }
    // A call, or headphones coming or going, stops the engine. Finish with what
    // was heard rather than sit there looking like it still listens.
    observers = [
      NotificationCenter.default.addObserver(
        forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
      ) { _ in input.finish() },
      NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
      ) { _ in input.finish() },
    ]
  }

  func start() throws {
    engine.prepare()
    try engine.start()
  }

  func stop() {
    guard !observers.isEmpty else { return }
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    input.finish()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func convert(_ buffer: AVAudioPCMBuffer) {
    let ratio = format.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
    nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
    var error: NSError?
    let status = converter.convert(to: output, error: &error) { _, inputStatus in
      inputStatus.pointee = pending == nil ? .noDataNow : .haveData
      defer { pending = nil }
      return pending
    }
    guard status != .error, output.frameLength > 0 else { return }
    input.yield(AnalyzerInput(buffer: output))
  }
}
