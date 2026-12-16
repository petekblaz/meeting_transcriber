@preconcurrency import AVFoundation
import Observation
import SwiftUI

/// Plays a meeting's audio.m4a inside the app (instead of handing it to Music/QuickTime).
@MainActor @Observable
final class AudioPlayer {
    private(set) var isPlaying = false
    private(set) var duration: TimeInterval = 0
    var currentTime: TimeInterval = 0
    var rate: Float = 1 { didSet { player?.rate = rate } }

    private var player: AVAudioPlayer?
    private var timer: Timer?

    init(url: URL) {
        player = try? AVAudioPlayer(contentsOf: url)
        player?.enableRate = true
        player?.prepareToPlay()
        duration = player?.duration ?? 0
    }

    var isAvailable: Bool { player != nil }

    func toggle() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            stopTimer()
        } else {
            player.rate = rate
            player.play()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
        isPlaying = player.isPlaying
    }

    func seek(to time: TimeInterval) {
        player?.currentTime = max(0, min(time, duration))
        currentTime = player?.currentTime ?? 0
    }

    func skip(_ seconds: TimeInterval) { seek(to: currentTime + seconds) }

    func stop() {
        player?.stop()
        stopTimer()
        isPlaying = false
    }

    private func tick() {
        guard let player else { return }
        currentTime = player.currentTime
        if !player.isPlaying {
            isPlaying = false
            stopTimer()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

struct AudioPlayerBar: View {
    @State private var player: AudioPlayer
    @State private var scrubbing = false

    init(url: URL) {
        _player = State(initialValue: AudioPlayer(url: url))
    }

    var body: some View {
        if player.isAvailable {
            HStack(spacing: 10) {
                Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
                    .help("Back 15 seconds")
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 16)
                }
                .help("Play / pause")
                Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
                    .help("Forward 15 seconds")

                Text(player.currentTime.durationString).monospacedDigit().foregroundStyle(.secondary)
                Slider(value: Binding(get: { player.currentTime }, set: { player.seek(to: $0) }),
                       in: 0...max(player.duration, 1))
                Text(player.duration.durationString).monospacedDigit().foregroundStyle(.secondary)

                Picker("Speed", selection: Binding(get: { player.rate }, set: { player.rate = $0 })) {
                    Text("1×").tag(Float(1))
                    Text("1.5×").tag(Float(1.5))
                    Text("2×").tag(Float(2))
                }
                .labelsHidden()
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .onDisappear { player.stop() }
        }
    }
}
