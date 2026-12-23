import AVFoundation
import Foundation
import Speech

// Only interactive Mac setup may request permission or install speech assets.
// The paired reader cannot choose an input, change locale or enable voice on the Mac.
struct Input: Codable {
    let uid: String
    let locale: String
}

struct Failure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func emit(_ event: [String: String]) {
    guard var data = try? JSONSerialization.data(withJSONObject: event) else { exit(1) }
    data.append(10)
    FileHandle.standardOutput.write(data)
}

func transcriber(for locale: Locale) async throws -> SpeechTranscriber {
    guard SpeechTranscriber.isAvailable,
          let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
    else { throw Failure("Local speech is unavailable for this Mac or language.") }
    return SpeechTranscriber(locale: supported, preset: .transcription)
}

func microphones() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
}

func configure(_ device: AVCaptureDevice, locale: Locale, destination: URL) async throws {
    let module = try await transcriber(for: locale)
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
        throw Failure("Allow microphone access in Mac System Settings → Privacy & Security.")
    }
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
        try await request.downloadAndInstall()
    }
    guard device.isConnected else { throw Failure("Reconnect the selected microphone and try again.") }
    let data = try JSONEncoder().encode(Input(uid: device.uniqueID, locale: locale.identifier))
    try data.write(to: destination, options: .atomic)
}

#if !MENU_APP
func setup(_ path: String) async throws {
    let devices = microphones()
    guard !devices.isEmpty else { throw Failure("Connect your AirPods to this Mac first.") }
    for (i, device) in devices.enumerated() { print("\(i+1). \(device.localizedName)") }
    print("Choose your AirPods microphone number (blank cancels):")
    guard let line = readLine(), let index = Int(line), index > 0, index <= devices.count else {
        throw Failure("No microphone chosen.")
    }
    let device = devices[index-1]
    print("Speech locale (Return for \(Locale.current.identifier), e.g. en-CA):")
    let name = readLine() ?? ""
    let locale = name.isEmpty ? Locale.current : Locale(identifier: name)
    print("Preparing the local Apple speech model…")
    try await configure(device, locale: locale, destination: URL(fileURLWithPath: path))
    print("Enabled KOdex push-to-talk with \(device.localizedName). Restart the Mac bridge.")
}

// The microphone can switch sample rates as Bluetooth changes audio profiles.
// Decode each packet using its actual PCM format, then resample for Speech.
final class AudioFeed {
    let format: AVAudioFormat
    let stream: AsyncStream<AnalyzerInput>.Continuation
    private var converter: AVAudioConverter?
    private(set) var frames = 0
    private(set) var peak = 0.0
    private var firstSignalFrame: Int?
    var seconds: Double { Double(frames) / format.sampleRate }
    // Bluetooth can deliver zero-filled packets while the input route wakes.
    // Allow a short settling period after the first real sample, with a bound
    // so noise suppression in a quiet room never makes the user speak to start.
    var readyForSpeech: Bool {
        if seconds >= 2 { return true }
        guard let firstSignalFrame else { return false }
        return Double(frames - firstSignalFrame) / format.sampleRate >= 0.4
    }
    var level: String { peak == 0 ? "silent" : "\(Int((20 * log10(peak)).rounded())) dBFS" }

    init(_ format: AVAudioFormat, _ stream: AsyncStream<AnalyzerInput>.Continuation) {
        self.format = format
        self.stream = stream
    }

    func push(_ buffer: AVAudioPCMBuffer) throws {
        if buffer.format == format {
            try deliver(buffer)
            return
        }
        if converter?.inputFormat != buffer.format {
            try drain()
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter else { throw Failure("Unsupported microphone format.") }
        try convert(buffer, with: converter)
    }

    private func convert(_ input: AVAudioPCMBuffer?, with converter: AVAudioConverter) throws {
        var pending = input
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)
            else { throw Failure("Cannot allocate speech buffer.") }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in
                if let packet = pending {
                    pending = nil
                    status.pointee = .haveData
                    return packet
                }
                status.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            guard status != .error else { throw Failure("Microphone audio conversion failed.") }
            if output.frameLength > 0 { try deliver(output) }
            if status != .haveData || output.frameLength == 0 { return }
        }
    }

    private func deliver(_ buffer: AVAudioPCMBuffer) throws {
        let n = Int(buffer.frameLength)
        if let data = buffer.int16ChannelData?[0] {
            for i in 0..<n { peak = max(peak, abs(Double(data[i])) / 32768) }
        } else if let data = buffer.floatChannelData?[0] {
            for i in 0..<n { peak = max(peak, abs(Double(data[i]))) }
        } else if let data = buffer.int32ChannelData?[0] {
            for i in 0..<n { peak = max(peak, abs(Double(data[i])) / 2147483648) }
        } else {
            throw Failure("Unsupported speech analysis format.")
        }
        if firstSignalFrame == nil && peak > 0 { firstSignalFrame = frames }
        frames += n
        stream.yield(AnalyzerInput(buffer: buffer))
    }

    func drain() throws {
        if let converter { try convert(nil, with: converter) }
        converter = nil
    }

    func finish() throws {
        try drain()
        // End short utterances cleanly without recording anything after Stop.
        let length = AVAudioFrameCount(format.sampleRate * 0.5)
        if let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length) {
            silence.frameLength = length
            for block in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                if let data = block.mData { memset(data, 0, Int(block.mDataByteSize)) }
            }
            stream.yield(AnalyzerInput(buffer: silence))
        }
        stream.finish()
    }

    var noTranscript: String {
        if frames == 0 { return "No microphone audio arrived. Reconnect AirPods." }
        if peak == 0 { return "AirPods sent silence. Check mute and Mac Sound → Input." }
        if peak < 0.003 { return "Very low microphone level. Check AirPods in Mac Sound → Input." }
        if seconds < 1 { return "Recording too short. Speak for at least one second." }
        return "Audio received but no words recognized. Check the speech language on the Mac."
    }
}

final class Samples: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let feed: AudioFeed
    let test: Bool
    var ready = false
    init(_ feed: AudioFeed, test: Bool) {
        self.feed = feed
        self.test = test
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0 else { return }
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let pcm = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: pcm),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { emit(["error": "Cannot decode microphone format."]); exit(1) }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
            into: buffer.mutableAudioBufferList) == noErr else {
            emit(["error": "Cannot read AirPods audio. Reconnect and retry."])
            exit(1)
        }
        do { try feed.push(buffer) }
        catch { emit(["error": "Cannot convert microphone audio."]); exit(1) }
        if !ready && feed.readyForSpeech {
            ready = true
            if test { print("Listening. Say a full sentence, then press Return to stop.") }
            else { emit(["status": "listening"]) }
        }
    }
}

// A paired Bluetooth input can appear before it can be opened. Retry only
// acquisition of that exact input, before any capture session is running.
func openMicrophone(_ uid: String) throws -> AVCaptureDeviceInput {
    for attempt in 0...4 {
        if attempt > 0 { Thread.sleep(forTimeInterval: 0.35) }
        if let device = AVCaptureDevice(uniqueID: uid), device.isConnected, device.hasMediaType(.audio),
           let mic = try? AVCaptureDeviceInput(device: device) {
            return mic
        }
    }
    throw Failure("Cannot open the selected microphone. Check its connection and Mac microphone access.")
}

// Configure, start and stop the session exclusively on one background thread.
func capture(_ uid: String, _ feed: AudioFeed, test: Bool) throws {
    let mic = try openMicrophone(uid)
    let device = mic.device
    let observer = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
        object: device, queue: nil) { _ in
        emit(["error": "AirPods disconnected. Nothing sent."])
        exit(1)
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let session = AVCaptureSession()
    let runtimeError = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
        object: session, queue: nil) { _ in
        emit(["error": "Audio capture interrupted. Nothing sent."])
        exit(1)
    }
    defer { NotificationCenter.default.removeObserver(runtimeError) }
    let output = AVCaptureAudioDataOutput()
    guard session.canAddInput(mic) else { throw Failure("Cannot open the selected microphone.") }
    session.addInput(mic)
    guard session.canAddOutput(output) else { throw Failure("Cannot capture audio.") }
    session.addOutput(output)
    let samples = Samples(feed, test: test)
    let queue = DispatchQueue(label: "local.kodex.voice.samples")
    output.setSampleBufferDelegate(samples, queue: queue)
    defer { output.setSampleBufferDelegate(nil, queue: nil) }
    session.startRunning()
    guard session.isRunning else { throw Failure("Could not start the microphone.") }
    guard let line = readLine(), test || line == "stop" else { exit(1) }
    session.stopRunning()
    try withExtendedLifetime(samples) { try queue.sync { try feed.finish() } }
    guard device.isConnected else { throw Failure("AirPods disconnected. Nothing sent.") }
}

func record(_ input: Input, test: Bool) async throws {
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
        throw Failure("Allow microphone access on the Mac and run voice setup again.")
    }
    let module = try await transcriber(for: Locale(identifier: input.locale))
    guard await AssetInventory.status(forModules: [module]) == .installed,
          let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
    else { throw Failure("Run voice setup on the Mac to install the local speech model.") }
    let analyzer = SpeechAnalyzer(modules: [module])
    try await analyzer.prepareToAnalyze(in: format)
    let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let results = Task {
        var text = ""
        for try await result in module.results where result.isFinal {
            text += String(result.text.characters)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    try await analyzer.start(inputSequence: stream)
    // Keep blocking capture calls and stdin off Swift's cooperative executor.
    let stats: (seconds: Double, level: String, noTranscript: String) = try await withCheckedThrowingContinuation { done in
        DispatchQueue.global().async {
            do {
                let feed = AudioFeed(format, continuation)
                try capture(input.uid, feed, test: test)
                done.resume(returning: (feed.seconds, feed.level, feed.noTranscript))
            } catch { done.resume(throwing: error) }
        }
    }
    try await analyzer.finalizeAndFinishThroughEndOfInput()
    let text = try await results.value
    if test {
        print("Captured \(String(format: "%.1f", stats.seconds)) s, peak \(stats.level), language \(input.locale).")
    }
    guard !text.isEmpty else { throw Failure(stats.noTranscript) }
    if test { print("Speech recognized locally. Nothing sent to Codex.") }
    else { emit(["text": text]) }
}

#if !VOICE_TEST
@main struct Voice {
    static func main() async {
        let args = CommandLine.arguments
        do {
            if args.count == 2 && args[1] == "--check" {
                print("Voice worker built. No microphone or speech assets accessed.")
            } else if args.count == 3 && args[1] == "--setup" {
                try await setup(args[2])
            } else if args.count == 2 || (args.count == 3 && args[1] == "--test") {
                let test = args.count == 3
                alarm(test ? 45 : 100)
                let data = try Data(contentsOf: URL(fileURLWithPath: args.last!))
                try await record(JSONDecoder().decode(Input.self, from: data), test: test)
            } else { exit(1) }
        } catch {
            let message = (error as? Failure)?.message ?? "Local transcription failed. Check AirPods and speech setup on the Mac."
            if args.contains("--setup") { print(message, error.localizedDescription) }
            else if args.contains("--test") { print(message) }
            else { emit(["error": message]) }
            exit(1)
        }
    }
}
#endif
#endif
