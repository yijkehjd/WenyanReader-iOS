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
    private var generation = 0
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
        status = "正在启动朗读…"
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
        generation += 1   // 让旧的合成回调 / delegate 回调全部失效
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
        let g = generation
        DispatchQueue.main.async {
            guard self.generation == g else { return }
            self.currentLabel = item.label
            self.status = "正在合成 · \(item.emotion.rawValue)"
        }
        TTSService.shared.synthesize(text: item.text, emotion: item.emotion, rate: rate) { [weak self] payload in
            guard let self = self, self.generation == g, !self.pausedByUser, self.isPlaying else { return }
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
            // 系统兜底也优先使用高质量增强中文音色，并做逐句韵律起伏与情感停顿
            let sentences = GuwenPreprocessor.splitSentencesPublic(text)
            let voice = SystemVoice.best()
            for (i, s) in sentences.enumerated() {
                let u = AVSpeechUtterance(string: s)
                u.voice = voice
                let tail = s.last
                let exclaim = tail == "？" || tail == "！"
                // 固定韵律曲线（等价于轻微正弦起伏，避免依赖平台数学符号）
                let curve: [Double] = [0.0, 0.030, 0.021, -0.006, -0.028, -0.024, 0.004, 0.027]
                let wave = curve[i % curve.count]
                let rate = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(r) * (exclaim ? 1.05 : 1.0)
                u.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             max(AVSpeechUtteranceMinimumSpeechRate, rate))
                u.pitchMultiplier = Float(max(0.5, min(2.0, pitch + wave + (exclaim ? 0.07 : 0))))
                u.preUtteranceDelay = i == 0 ? 0.02 : 0.03
                let inner = s.hasSuffix("，") || s.hasSuffix("、")
                u.postUtteranceDelay = i == sentences.count - 1 ? pause
                    : (inner ? pause * 0.32 : pause * 0.68)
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

/// 挑选设备上质量最好的中文系统语音：优先「增强 /  premium」音色，其次普通话，最后语言兜底
enum SystemVoice {
    static func best() -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("zh") }
        let preferred = ["zh-CN", "zh-Hans", "zh_TW", "zh-Hant"]
        func quality(_ v: AVSpeechSynthesisVoice) -> Int {
            var score = 0
            // 增强音色优于默认合成音色
            if v.quality == .enhanced { score += 100 }
            if let i = preferred.firstIndex(where: { v.language.hasPrefix($0) }) { score += 30 - i }
            let n = v.name.lowercased()
            if n.contains("tingting") || n.contains("ting-ting") { score += 12 }
            if n.contains("enhanced") || n.contains("premium") || n.contains("siri") { score += 20 }
            return score
        }
        return voices.max { quality($0) < quality($1) }
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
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
