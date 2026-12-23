// Exercise startup with synthetic PCM only. No microphone or speech assets.
import AVFoundation
import Speech

@main struct VoiceStartupTest {
    static func main() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)!
        func feed() -> AudioFeed {
            let (_, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
            return AudioFeed(format, continuation)
        }
        func send(_ target: AudioFeed, _ packets: Int, level: Int16 = 0) throws {
            let packet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            packet.frameLength = 1600
            packet.int16ChannelData![0].update(repeating: level, count: 1600)
            for _ in 0..<packets { try target.push(packet) }
        }

        let cold = feed()
        try send(cold, 9)
        precondition(!cold.readyForSpeech)
        try send(cold, 3, level: 3)
        precondition(!cold.readyForSpeech)
        try send(cold, 1, level: 3)
        precondition(cold.readyForSpeech)

        let warm = feed()
        try send(warm, 4, level: 320)
        precondition(warm.readyForSpeech)

        let quiet = feed()
        try send(quiet, 19)
        precondition(!quiet.readyForSpeech)
        try send(quiet, 1)
        precondition(quiet.readyForSpeech && quiet.peak == 0)
        print("Cold, warm, and fully silent input checks passed.")
    }
}
