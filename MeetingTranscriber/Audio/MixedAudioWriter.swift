@preconcurrency import AVFoundation

/// Mixes my mic and the call audio into one mono AAC file (audio.m4a) for listening,
/// and also keeps each side in its own file (me.m4a, others.m4a), so a later
/// transcription from the recording still knows which words are mine.
/// Both inputs are 16 kHz Int16 streams that arrive in independent chunks.
final class MixedAudioWriter: @unchecked Sendable {
    static let trackFileNames: [AudioSource: String] = [.me: "me.m4a", .others: "others.m4a"]

    private let queue = DispatchQueue(label: "audio.writer")
    private var file: AVAudioFile?
    private var tracks: [AudioSource: AVAudioFile] = [:]
    private let singleTrack: Bool
    /// Samples written per track, to line tracks up with the start of the recording.
    private var trackSamples: [AudioSource: Int] = [:]
    private let startedAt = Date()
    private var me: [Int16] = []
    private var others: [Int16] = []
    /// If one side has this much audio and the other none, the other side is silent/stopped.
    private let maxLag = Int(PCMResampler.sampleRate) * 2
    private let floatFormat = AVAudioFormat(standardFormatWithSampleRate: PCMResampler.sampleRate, channels: 1)!

    init(url: URL, saveSeparateTracks: Bool = true) throws {
        self.singleTrack = !saveSeparateTracks
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: PCMResampler.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        if saveSeparateTracks {
            let folder = url.deletingLastPathComponent()
            for (source, name) in Self.trackFileNames {
                tracks[source] = try? AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: settings,
                                                  commonFormat: .pcmFormatFloat32, interleaved: false)
            }
        }
    }

    func append(_ samples: [Int16], from source: AudioSource) {
        let arrivedAt = Date()
        queue.async {
            if self.singleTrack {
                self.writeDirect(samples)
                return
            }
            self.writeTrack(samples, source: source, arrivedAt: arrivedAt)
            switch source {
            case .me: self.me.append(contentsOf: samples)
            case .others: self.others.append(contentsOf: samples)
            }
            self.drain(flush: false)
        }
    }

    private func writeDirect(_ samples: [Int16]) {
        guard !samples.isEmpty, let file,
              let buffer = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let out = buffer.floatChannelData?[0] else { return }
        for i in samples.indices { out[i] = Float(samples[i]) / 32768 }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try? file.write(from: buffer)
    }

    func close() {
        queue.sync {
            drain(flush: true)
            file?.close()
            file = nil
            tracks.values.forEach { $0.close() }
            tracks = [:]
        }
    }

    private func writeTrack(_ samples: [Int16], source: AudioSource, arrivedAt: Date) {
        guard let track = tracks[source] else { return }
        var samples = samples
        if trackSamples[source] == nil {
            // This side started late (the call audio starts ~1.5 s after the mic):
            // pad with silence so both tracks share the same timeline.
            let lead = max(0, Int(arrivedAt.timeIntervalSince(startedAt) * PCMResampler.sampleRate) - samples.count)
            samples.insert(contentsOf: repeatElement(0, count: lead), at: 0)
        }
        trackSamples[source, default: 0] += samples.count
        guard let buffer = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let out = buffer.floatChannelData?[0] else { return }
        for i in samples.indices { out[i] = Float(samples[i]) / 32768 }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try? track.write(from: buffer)
    }

    private func drain(flush: Bool) {
        if flush || me.count > maxLag && others.isEmpty { padShorter() }
        if flush || others.count > maxLag && me.isEmpty { padShorter() }
        let n = min(me.count, others.count)
        guard n > 0, let file, let buffer = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: AVAudioFrameCount(n)),
              let out = buffer.floatChannelData?[0] else { return }
        for i in 0..<n {
            let mixed = (Float(me[i]) + Float(others[i])) / 32768
            out[i] = max(-1, min(1, mixed))
        }
        buffer.frameLength = AVAudioFrameCount(n)
        try? file.write(from: buffer)
        me.removeFirst(n)
        others.removeFirst(n)
    }

    private func padShorter() {
        if me.count < others.count { me.append(contentsOf: repeatElement(0, count: others.count - me.count)) }
        if others.count < me.count { others.append(contentsOf: repeatElement(0, count: me.count - others.count)) }
    }
}
