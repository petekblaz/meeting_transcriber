import Foundation

/// One Soniox real-time transcription stream over WebSocket.
/// We run two: one for my mic, one for the call audio, so "me" is always known.
/// Docs: https://soniox.com/docs/stt/api-reference/websocket-api
final class SonioxSession: NSObject, @unchecked Sendable {
    struct Token: Sendable {
        var text: String
        var startMs: Int
        var endMs: Int
        var isFinal: Bool
        var speaker: String?
        var language: String?
    }

    enum Event: Sendable {
        /// New final tokens (never change again) + the current non-final tail (replaced every time).
        case tokens(final: [Token], partial: [Token])
        case error(String)
        /// The connection dropped; audio sent while reconnecting is not transcribed live.
        case interrupted
        case finished
    }

    struct Config {
        var apiKey: String
        var model = "stt-rt-v5"
        var languageHints: [String]
        var diarization: Bool
        var terms: [String]
        var general: [(String, String)]
        var label = ""
    }

    private static let endpoint = URL(string: "wss://stt-rt.soniox.com/transcribe-websocket")!

    private let config: Config
    private let onEvent: @Sendable (Event) -> Void
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var keepAlive: Timer?
    private var isFinishing = false
    private var isClosed = false
    private var finishedContinuation: CheckedContinuation<Void, Never>?
    /// Milliseconds of audio before the current connection (after a reconnect).
    private var offsetMs = 0
    private var sentSamples = 0
    private var reconnects = 0
    private var isReconnecting = false

    init(config: Config, onEvent: @escaping @Sendable (Event) -> Void) {
        self.config = config
        self.onEvent = onEvent
        super.init()
        session = URLSession(configuration: .default)
    }

    func start() {
        connect()
        DispatchQueue.main.async {
            self.keepAlive = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                self?.task?.send(.string(#"{"type":"keepalive"}"#)) { _ in }
            }
        }
    }

    private func connect() {
        var request = URLRequest(url: Self.endpoint)
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        let task = session.webSocketTask(with: request)
        lock.withLock {
            self.task = task
            offsetMs = Int(Double(sentSamples) / PCMResampler.sampleRate * 1000)
        }
        task.resume()
        Diag.log("soniox[\(config.label)]: connecting")
        task.send(.string(startMessage())) { [weak self] error in
            guard let self, let error, self.lock.withLock({ self.task === task }) else { return }
            self.handleFailure(error.localizedDescription)
        }
        receive(on: task)
    }

    private func startMessage() -> String {
        var context: [String: Any] = [:]
        let terms = config.terms.filter { !$0.isEmpty }
        if !terms.isEmpty { context["terms"] = terms }
        if !config.general.isEmpty {
            context["general"] = config.general.map { ["key": $0.0, "value": $0.1] }
        }
        var body: [String: Any] = [
            "model": config.model,
            "audio_format": "pcm_s16le",
            "sample_rate": Int(PCMResampler.sampleRate),
            "num_channels": 1,
            "language_hints": config.languageHints,
            "enable_language_identification": true,
            "enable_speaker_diarization": config.diarization,
            "enable_endpoint_detection": true,
        ]
        if !context.isEmpty { body["context"] = context }
        let data = try! JSONSerialization.data(withJSONObject: body)
        return String(decoding: data, as: UTF8.self)
    }

    /// Seconds of audio streamed so far (what Soniox bills for).
    var audioSeconds: Double {
        lock.withLock { Double(sentSamples) / PCMResampler.sampleRate }
    }

    func send(_ samples: [Int16]) {
        let task: URLSessionWebSocketTask? = lock.withLock {
            guard !isFinishing, !isClosed else { return nil }
            sentSamples += samples.count
            return self.task
        }
        guard let task else { return }
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) } // little-endian on Apple Silicon/Intel
        task.send(.data(data)) { _ in }
    }

    /// Asks Soniox to finalize everything and waits (max ~15 s) for the last tokens.
    func finish() async {
        let task: URLSessionWebSocketTask? = lock.withLock {
            isFinishing = true
            return isClosed ? nil : self.task
        }
        guard let task else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock { finishedContinuation = continuation }
            task.send(.string("")) { _ in } // empty frame = end of audio
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak self] in self?.close() }
        }
    }

    func close() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            isClosed = true
            defer { finishedContinuation = nil }
            return finishedContinuation
        }
        DispatchQueue.main.async { self.keepAlive?.invalidate() }
        task?.cancel(with: .normalClosure, reason: nil)
        continuation?.resume()
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(message):
                switch message {
                case let .string(text): self.handle(Data(text.utf8))
                case let .data(data): self.handle(data)
                @unknown default: break
                }
                if !self.lock.withLock({ self.isClosed }) { self.receive(on: task) }
            case let .failure(error):
                // Ignore failures of an old connection we already replaced.
                if self.lock.withLock({ self.task === task }) {
                    self.handleFailure(error.localizedDescription)
                }
            }
        }
    }

    private func handle(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let message = json["error_message"] as? String {
            let code = json["error_code"] as? Int ?? 0
            Diag.log("soniox[\(config.label)]: error \(code) \(message)")
            // 408/413/5xx: connection-level problem (timeout, max duration, server) -> reconnect.
            if code == 408 || code == 413 || code >= 500 {
                reconnect(reason: message)
            } else {
                onEvent(.error("Soniox: \(message) (\(code))"))
                close()
            }
            return
        }
        let offset = lock.withLock { offsetMs }
        let tokens = (json["tokens"] as? [[String: Any]] ?? []).compactMap { t -> Token? in
            guard let text = t["text"] as? String, text != "<fin>" else { return nil }
            return Token(text: text,
                         startMs: (t["start_ms"] as? Int ?? 0) + offset,
                         endMs: (t["end_ms"] as? Int ?? 0) + offset,
                         isFinal: t["is_final"] as? Bool ?? false,
                         speaker: t["speaker"] as? String,
                         language: t["language"] as? String)
        }
        if !tokens.isEmpty { lock.withLock { reconnects = 0 } }
        onEvent(.tokens(final: tokens.filter(\.isFinal), partial: tokens.filter { !$0.isFinal }))
        if json["finished"] as? Bool == true {
            Diag.log("soniox[\(config.label)]: finished")
            onEvent(.finished)
            close()
        }
    }

    private func handleFailure(_ message: String) {
        Diag.log("soniox[\(config.label)]: connection failure: \(message)")
        let (finishing, closed) = lock.withLock { (isFinishing, isClosed) }
        if closed { return }
        if finishing { close(); return }
        reconnect(reason: message)
    }

    /// Keeps trying for as long as we are recording (VPN drops, Wi-Fi changes, server restarts).
    /// Waits 1, 2, 4, 8, then 15 s between attempts; only one reconnect runs at a time.
    private func reconnect(reason: String) {
        let attempt: Int? = lock.withLock {
            guard !isReconnecting, !isClosed, !isFinishing else { return nil }
            isReconnecting = true
            reconnects += 1
            return reconnects
        }
        guard let attempt else { return }
        if attempt == 1 { onEvent(.interrupted) }
        Diag.log("soniox[\(config.label)]: reconnecting (attempt \(attempt)): \(reason)")
        task?.cancel(with: .goingAway, reason: nil)
        let delay = min(pow(2, Double(attempt - 1)), 15)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let stop = self.lock.withLock { () -> Bool in
                self.isReconnecting = false
                return self.isClosed || self.isFinishing
            }
            if !stop { self.connect() }
        }
    }
}
