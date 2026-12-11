import AVFoundation
import Foundation
import Observation

// ┌──────────────────────────────────────────────────────────────────┐
// │ Playback：结果页底栏的播放器。                                       │
// │ AVAudioPlayer + 20Hz 轮询 currentTime，视图据此高亮正在播放的段落。  │
// └──────────────────────────────────────────────────────────────────┘

@MainActor @Observable
final class Playback {
    private(set) var time: Double = 0
    private(set) var duration: Double
    private(set) var isPlaying = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?

    init(url: URL?, fallbackDuration: Double) {
        player = url.flatMap { try? AVAudioPlayer(contentsOf: $0) }
        player?.prepareToPlay()
        duration = player?.duration ?? fallbackDuration
    }

    var canPlay: Bool { player != nil }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let player, player.play() else { return }
        isPlaying = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func pause() {
        player?.pause()
        stopTimer()
    }

    func seek(_ seconds: Double, autoplay: Bool = true) {
        player?.currentTime = max(0, min(seconds, duration))
        time = player?.currentTime ?? seconds
        if autoplay, !isPlaying { play() }
    }

    func stop() {
        player?.stop()
        stopTimer()
    }

    private func poll() {
        guard let player else { return }
        time = player.currentTime
        if !player.isPlaying { stopTimer() }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        isPlaying = false
    }
}
