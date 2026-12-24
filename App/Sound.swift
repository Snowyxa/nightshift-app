import AVFoundation
import NaturalLanguage
import UniformTypeIdentifiers

/// Turns any sound into what the server wants: 16 kHz, 16 bit, one channel.
enum Sound {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    static let longest = 15 * 60

    static func isSound(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension)?.conforms(to: .audio) == true
    }

    static func read(_ url: URL) async throws -> Data {
        try await Task.detached {
            let file = try AVAudioFile(forReading: url)
            guard Double(file.length) / file.processingFormat.sampleRate <= Double(longest) else {
                throw ServerError(status: 413, text: "This recording is too long. 15 minutes is the most.")
            }
            guard let converter = AVAudioConverter(from: file.processingFormat, to: format),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768)
            else { throw ServerError(status: 415, text: "I can't read this recording.") }
            var out = Data()
            while file.framePosition < file.length {
                try file.read(into: buffer)
                if buffer.frameLength == 0 { break }
                out.append(convert(buffer, with: converter))
            }
            return out
        }.value
    }

    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> Data {
        let room = AVAudioFrameCount(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return Data() }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : buffer
        }
        guard let samples = out.int16ChannelData else { return Data() }
        return Data(bytes: samples[0], count: Int(out.frameLength) * 2)
    }
}

/// Collects sound from the microphone. The microphone has its own thread, so a lock guards the data.
private final class Tape: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func add(_ more: Data) -> Int { lock.withLock { data.append(more); return data.count } }
    func take() -> Data { lock.withLock { defer { data = Data() }; return data } }
}

@MainActor @Observable
final class Recorder {
    private(set) var recording = false
    /// 0 (silent) to 1 (loud), for the moving bars.
    private(set) var level = 0.0
    private(set) var seconds = 0
    /// Is called once when you stop talking. Only used in a spoken conversation.
    var onPause: (() -> Void)?

    private let engine = AVAudioEngine()
    private let tape = Tape()
    private var heard = false
    private var quietSince = Date()
    private var floor = 0.01

    func start() async throws {
        guard !recording else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            throw ServerError(status: 0, text: "Night Shift may not use the microphone. Turn it on in Settings.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let converter = AVAudioConverter(from: format, to: Sound.format) else {
            throw ServerError(status: 0, text: "The microphone isn't available right now.")
        }
        _ = tape.take()
        (heard, quietSince, floor, seconds) = (false, Date(), 0.01, 0)
        input.removeTap(onBus: 0)
        Self.listen(input, format: format, converter: converter, tape: tape) { [weak self] volume, size in
            Task { @MainActor in self?.hear(volume, size) }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        recording = true
    }

    // Outside the main actor on purpose: the block runs on the microphone's thread.
    private nonisolated static func listen(_ input: AVAudioInputNode, format: AVAudioFormat, converter: AVAudioConverter,
                                           tape: Tape, heard: @escaping @Sendable (Double, Int) -> Void) {
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            let data = Sound.convert(buffer, with: converter)
            let sum = data.withUnsafeBytes { raw in
                raw.bindMemory(to: Int16.self).reduce(0.0) { $0 + pow(Double($1) / 32768, 2) }
            }
            heard(sqrt(sum / Double(max(data.count / 2, 1))), tape.add(data))
        }
    }

    private func hear(_ volume: Double, _ size: Int) {
        guard recording else { return }
        level = min(1, volume * 8)
        seconds = size / 32_000
        // Learns how loud the room is, so a fan doesn't count as talking.
        floor = volume < floor ? volume : min(floor * 1.01, 0.03)
        if volume > max(floor * 3, 0.012) {
            heard = true
            quietSince = Date()
        } else if heard, Date().timeIntervalSince(quietSince) > 1.4 {
            heard = false
            onPause?()
        }
        if seconds >= Sound.longest { onPause?() }
    }

    @discardableResult
    func stop() -> Data {
        guard recording else { return Data() }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        recording = false
        level = 0
        return tape.take()
    }

    func close() {
        stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Reads answers aloud, with a voice in the language of the text.
@MainActor
final class Reader: NSObject, AVSpeechSynthesizerDelegate {
    private let voice = AVSpeechSynthesizer()
    private var waiting: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        voice.delegate = self
    }

    func read(_ text: String) async {
        stop()
        guard !text.isEmpty else { return }
        let words = AVSpeechUtterance(string: text)
        if let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue {
            let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
            words.voice = voices.max { $0.quality.rawValue < $1.quality.rawValue }
        }
        words.rate = AVSpeechUtteranceDefaultSpeechRate * Float(UserDefaults.standard.object(forKey: "speed") as? Double ?? 1)
        await withCheckedContinuation { next in
            waiting = next
            voice.speak(words)
        }
    }

    func stop() {
        voice.stopSpeaking(at: .immediate)
        finish()
    }

    private func finish() {
        waiting?.resume()
        waiting = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }
}
