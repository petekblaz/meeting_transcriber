@preconcurrency import AVFoundation
import Observation

/// One live recording: my mic + the call app's audio, each streamed to its own
/// Soniox session, optionally mixed into audio.m4a.
@MainActor @Observable
final class RecordingSession {
    enum Phase { case starting, recording, stopping }

    let transcript = LiveTranscript()
    private(set) var record: MeetingRecord
    let profile: Profile
    private(set) var phase: Phase = .starting
    private(set) var warnings: [String] = []
    /// A Soniox stream dropped at some point: the live transcript has gaps.
    private(set) var hadStreamProblems = false

    private var mic: MicCapture?
    private var tap: AppAudioTap?
    private var sonioxMe: SonioxSession?
    private var sonioxOthers: SonioxSession?
    private var writer: MixedAudioWriter?
    private var meters: [AudioMeter] = []
    private(set) var isMicOnly = false

    /// The record with the transcript so far. Saved every few seconds while recording.
    var liveRecord: MeetingRecord {
        var record = record
        record.segments = transcript.segments
        return record
    }

    init(record: MeetingRecord, profile: Profile) {
        self.record = record
        self.profile = profile
    }

    struct Options {
        var sonioxKey: String
        var languageHints: [String]
        var myName: String
        var echoCancellation: Bool
        var captureAllSystemAudio: Bool
        var audioURL: URL?
        /// In-person room recording: microphone only with multi-speaker diarization (no system audio tap).
        var micOnly: Bool = false
        /// Core Audio UID of the chosen microphone; empty string uses macOS default input.
        var microphoneUID: String = ""
    }

    func start(_ options: Options) async throws {
        guard !options.sonioxKey.isEmpty else {
            throw NSError(domain: "Recording", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Add your Soniox API key in Settings."])
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw NSError(domain: "Recording", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone."])
        }

        isMicOnly = options.micOnly
        if options.micOnly {
            record.speakersMixed = true
        }

        if let url = options.audioURL {
            do {
                writer = try MixedAudioWriter(url: url, saveSeparateTracks: !options.micOnly)
                record.audioFileName = url.lastPathComponent
            } catch {
                warnings.append("Audio file could not be created: \(error.localizedDescription)")
            }
        }

        let terms = profile.vocabulary + [options.myName] + record.context.participants
        let general = [("meeting", record.title), ("meeting type", profile.name)]
        func config(diarization: Bool, label: String) -> SonioxSession.Config {
            SonioxSession.Config(apiKey: options.sonioxKey, languageHints: options.languageHints,
                                 diarization: diarization, terms: terms, general: general, label: label)
        }

        let writer = self.writer

        if options.micOnly {
            let room = SonioxSession(config: config(diarization: true, label: "room"), onEvent: eventHandler(for: .others))
            sonioxOthers = room
            room.start()
            Diag.log("recording: start '\(record.title)' micOnly=true profile=\(profile.name)")

            let meterRoom = AudioMeter(label: "room")
            meters = [meterRoom]

            let mic = MicCapture()
            do {
                try mic.start(echoCancellation: false, deviceUID: options.microphoneUID) { samples in
                    meterRoom.add(samples)
                    room.send(samples)
                    writer?.append(samples, from: .others)
                }
                self.mic = mic
            } catch {
                Diag.log("mic: failed: \(error.localizedDescription)")
                warnings.append("Microphone: \(error.localizedDescription)")
            }

            if self.mic == nil {
                await stopStreams()
                throw NSError(domain: "Recording", code: 3, userInfo: [NSLocalizedDescriptionKey: warnings.joined(separator: "\n")])
            }
            phase = .recording
            return
        }

        let me = SonioxSession(config: config(diarization: false, label: "me"), onEvent: eventHandler(for: .me))
        let others = SonioxSession(config: config(diarization: true, label: "others"), onEvent: eventHandler(for: .others))
        sonioxMe = me
        sonioxOthers = others
        me.start()
        others.start()
        Diag.log("recording: start '\(record.title)' app=\(record.context.app.rawValue) profile=\(profile.name)")

        let meterMe = AudioMeter(label: "me"), meterOthers = AudioMeter(label: "others")
        meters = [meterMe, meterOthers]

        // Mic first. Opening the mic can switch Bluetooth headphones into headset mode, which
        // changes the output format; give that a moment to settle before tapping the call audio.
        let mic = MicCapture()
        do {
            try mic.start(echoCancellation: options.echoCancellation, deviceUID: options.microphoneUID) { samples in
                meterMe.add(samples)
                me.send(samples)
                writer?.append(samples, from: .me)
            }
            self.mic = mic
        } catch {
            Diag.log("mic: failed: \(error.localizedDescription)")
            warnings.append("Microphone: \(error.localizedDescription)")
        }
        try? await Task.sleep(for: .milliseconds(1500))

        let objects = options.captureAllSystemAudio || record.context.app == .other
            ? [] : CallDetector.audioProcessObjects(for: record.context.app)
        let tap = AppAudioTap(processObjects: objects)
        do {
            try tap.start { samples in
                meterOthers.add(samples)
                others.send(samples)
                writer?.append(samples, from: .others)
            }
            self.tap = tap
        } catch {
            Diag.log("tap: failed: \(error.localizedDescription)")
            warnings.append("Call audio: \(error.localizedDescription). Allow it in System Settings → Privacy & Security → Screen & System Audio Recording.")
        }

        if self.mic == nil && self.tap == nil {
            await stopStreams()
            throw NSError(domain: "Recording", code: 3, userInfo: [NSLocalizedDescriptionKey: warnings.joined(separator: "\n")])
        }
        phase = .recording
        watchForSilentCallAudio(meterOthers)
    }

    /// Exact digital silence for a long time usually means macOS isn't giving us the call audio
    /// (missing "System Audio Recording" permission), not that nobody talks.
    private func watchForSilentCallAudio(_ meter: AudioMeter) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard let self, self.phase == .recording, self.tap != nil, meter.peak == 0 else { return }
            Diag.log("recording: call audio silent after 25 s")
            self.warnings.append("No sound from the call yet. If others are talking, allow Meeting Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording (System Audio Recording Only), then record again.")
        }
    }

    /// A manual recording started before the call was detected: link it to the call app,
    /// so it stops when the call ends.
    func adopt(app: MeetingApp) {
        guard !isMicOnly, record.context.app == .other else { return }
        record.context.app = app
        if record.title == "Recording" { record.title = "\(app.displayName) call" }
        Diag.log("recording: linked to \(app.rawValue) call")
    }

    /// Stops audio, waits for the last words from Soniox, and returns the finished record.
    func stop() async -> MeetingRecord {
        phase = .stopping
        await stopStreams()
        transcript.clearPartial()
        record.segments = transcript.segments
        record.endedAt = Date()
        let seconds = streamedSeconds
        record.cost = MeetingCost(transcriptionSeconds: seconds, transcriptionUSD: MeetingCost.transcription(seconds: seconds))
        Diag.log("recording: streamed \(Int(seconds)) s to Soniox ≈ \(record.cost!.transcriptionUSD.usdString)")
        if record.audioFileName != nil && writer == nil { record.audioFileName = nil }
        return record
    }

    /// Audio sent to Soniox so far, both streams.
    var streamedSeconds: Double {
        (sonioxMe?.audioSeconds ?? 0) + (sonioxOthers?.audioSeconds ?? 0)
    }

    /// Live estimate of the transcription cost of this recording.
    var liveCostUSD: Double { MeetingCost.transcription(seconds: streamedSeconds) }

    private func stopStreams() async {
        meters.forEach { $0.logTotal() }
        mic?.stop()
        tap?.stop()
        mic = nil
        tap = nil
        async let a: Void = sonioxMe?.finish() ?? ()
        async let b: Void = sonioxOthers?.finish() ?? ()
        _ = await (a, b)
        writer?.close()
    }

    private func eventHandler(for source: AudioSource) -> @Sendable (SonioxSession.Event) -> Void {
        { [weak self] event in
            // DispatchQueue.main keeps events in order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch event {
                    case let .tokens(final, partial):
                        self.transcript.apply(final: final, partial: partial, source: source)
                    case .interrupted:
                        if !self.hadStreamProblems {
                            self.warnings.append("Live transcription lost its connection. Audio is still being saved and will be transcribed from the recording after the call.")
                        }
                        self.hadStreamProblems = true
                    case let .error(message):
                        self.hadStreamProblems = true
                        Diag.log("recording: \(message)")
                        self.warnings.append(message)
                    case .finished:
                        break
                    }
                }
            }
        }
    }
}

/// Logs how much audio arrives per source (every ~10 s), to debug silent recordings.
final class AudioMeter: @unchecked Sendable {
    private let label: String
    private let lock = NSLock()
    private var total = 0
    private var windowSamples = 0
    private var windowPeak: Int16 = 0
    private var maxPeak: Int16 = 0

    /// Loudest sample so far.
    var peak: Int16 { lock.withLock { maxPeak } }

    init(label: String) { self.label = label }

    func add(_ samples: [Int16]) {
        let peak = samples.lazy.map { $0 == .min ? .max : abs($0) }.max() ?? 0
        let line: String? = lock.withLock {
            let first = total == 0
            total += samples.count
            windowSamples += samples.count
            windowPeak = max(windowPeak, peak)
            maxPeak = max(maxPeak, peak)
            guard first || windowSamples >= Int(PCMResampler.sampleRate) * 10 else { return nil }
            defer { windowSamples = 0; windowPeak = 0 }
            return "audio[\(label)]: \(first ? "first audio" : "last 10 s") peak=\(windowPeak) total=\(String(format: "%.1f", Double(total) / PCMResampler.sampleRate)) s"
        }
        if let line { Diag.log(line) }
    }

    func logTotal() {
        let seconds = lock.withLock { Double(total) / PCMResampler.sampleRate }
        Diag.log("audio[\(label)]: total \(String(format: "%.1f", seconds)) s")
    }
}
