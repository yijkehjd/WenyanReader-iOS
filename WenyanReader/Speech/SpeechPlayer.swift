import Foundation
import AVFoundation
import SwiftUI

struct SpeechItem {
    let text: String
    let emotion: Emotion
    let label: String
}

/// 朗读播放器：单段/连续听书、播放暂停停止、语速、后台音频、情感语调与停顿
final class SpeechPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = SpeechPlayer()

    @Published var isPlaying = false
    @Published var currentLabel = ""
    @Published var status = "未播放"

    private var items: [SpeechItem] = []
    private var index = 0
    private var rate: Double = 1.0
    private var audioPlayer: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var pausedByUser = false
    private let lock = NSLock()

    private override init() {
        super.init()
        synthesizer.delegate = self
        configureSession()
    }

    private func configureSession() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try s.setActive(true)
        } catch { }
    }

    // MARK: 控制

    func play(items: [SpeechItem], rate: Double) {
        guard !items.isEmpty else { return }
        stop()
        self.items = items
        self.rate = max(0.5, min(2.0, rate))
        self.index = 0
        pausedByUser = false
        configureSession()
        isPlaying = true
        playCurrent()
    }

    func pause() {
        pausedByUser = true
        if let p = audioPlayer, p.isPlaying { p.pause() }
        if synthesizer.isSpeaking { synthesizer.pauseSpeaking(at: .immediate) }
        isPlaying = false
        status = "已暂停"
    }

    func resume() {
        pausedByUser = false
        configureSession()
        if let p = audioPlayer, !p.isPlaying { p.play(); isPlaying = true; status = "播放中"; return }
        if synthesizer.isPaused { synthesizer.continueSpeaking(); isPlaying = true; status = "播放中"; return }
        isPlaying = true
        playCurrent()
    }

    func stop() {
        audioPlayer?.stop(); audioPlayer = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        items = []; index = 0
        isPlaying = false; currentLabel = ""; status = "未播放"
    }

    func setRate(_ r: Double) {
        rate = max(0.5, min(2.0, r))
        audioPlayer?.rate = Float(rate)
    }

    func next() {
        guard !items.isEmpty else { return }
        audioPlayer?.stop(); audioPlayer = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        index += 1
        if index >= items.count { stop(); status = "播放完毕"; return }
        playCurrent()
    }

    // MARK: 播放链

    private func playCurrent() {
        guard index < items.count else { stop(); status = "播放完毕"; return }
        let item = items[index]
        DispatchQueue.main.async {
            self.currentLabel = item.label
            self.status = "正在合成 · \(item.emotion.rawValue)"
        }
        TTSService.shared.synthesize(text: item.text, emotion: item.emotion, rate: rate) { [weak self] payload in
            guard let self = self, !self.pausedByUser, self.isPlaying else { return }
            if let payload = payload { self.handle(payload) }
            else { self.next() }
        }
    }

    private func handle(_ payload: TTSPayload) {
        DispatchQueue.main.async { self.status = "播放中 · \(self.index + 1)/\(self.items.count)" }
        switch payload {
        case .audio(let data, let ext):
            let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("wenyan_\(index)_\(data.count).\(ext)")
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            do {
                let p = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
                p.delegate = self
                p.rate = Float(rate)
                p.prepareToPlay()
                audioPlayer = p
                p.play()
            } catch { next() }
        case .system(let text, let r, let pitch, let pause):
            // 按句拆分逐句合成，模拟语调起伏与情感停顿
            let sentences = GuwenPreprocessor.splitSentencesPublic(text)
            for (i, s) in sentences.enumerated() {
                let u = AVSpeechUtterance(string: s)
                u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
                u.rate = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(r)
                u.pitchMultiplier = Float(pitch + (i % 2 == 0 ? 0.03 : -0.02))
                u.postUtteranceDelay = i == sentences.count - 1 ? pause : pause * 0.4
                u.volume = 1.0
                synthesizer.speak(u)
            }
        }
    }

    // MARK: Delegates

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.next() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        // 只在本段最后一句结束后进入下一段
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) {
            if !synthesizer.isSpeaking { DispatchQueue.main.async { self.next() } }
        }
    }
}

extension GuwenPreprocessor {
    static func splitSentencesPublic(_ s: String) -> [String] {
        var out: [String] = []
        var buf = ""
        for ch in s {
            buf.append(ch)
            if "。！？；，".contains(ch), buf.count >= 4 { out.append(buf); buf = "" }
        }
        if !buf.trimmed.isEmpty { out.append(buf) }
        return out.isEmpty ? [s] : out
    }
}
