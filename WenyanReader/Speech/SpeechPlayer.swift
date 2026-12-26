import Foundation
import AVFoundation
import MediaPlayer
import SwiftUI

extension Notification.Name {
    /// 本章朗读完毕且开启跨章连播时发出，由阅读页以当前章节状态接管加载下一章
    static let wenyanSpeechChapterEnd = Notification.Name("wenyanSpeechChapterEnd")
}

struct SpeechItem {
    let text: String
    let emotion: Emotion
    let label: String
    var paragraphIndex: Int = -1
}

/// 朗读播放器：连续听书、断点续播、播放暂停停止、语速音调、后台音频、情感语调与停顿。
/// 听书体验加固（借鉴 legadoC / candela / moyin-reader / ColorTxt）：
/// 1) **预取下一段** + 双看门狗：段间零等待、任何引擎卡死都不会停在「正在合成」；
/// 2) **锁屏 / 控制中心 / 耳机线控**：MPRemoteCommandCenter + NowPlaying 信息；
/// 3) **音频中断恢复**：来电、耳机插拔自动暂停 / 恢复；
/// 4) **睡眠定时**（分钟数或读完本章停）与 **跨章自动连播** 回调；
/// 5) **边听边读同步**：对外发布 currentParagraphIndex，阅读页高亮并滚动到当前段。
final class SpeechPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = SpeechPlayer()

    @Published var isPlaying = false
    @Published var currentLabel = ""
    @Published var status = "未播放"
    @Published var engineName = ""
    @Published var currentParagraphIndex = -1

    /// 书名 · 章节名，用于锁屏 / 控制中心显示
    var contextTitle = "文言阅"

    private enum Phase { case idle, synthesizing, playing }
    private var phase: Phase = .idle

    private var items: [SpeechItem] = []
    private var index = 0
    private var rate: Double = 1.0
    private var audioPlayer: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var pausedByUser = false
    private var generation = 0
    /// 预取缓存：段索引 → 已合成音频（仅在主线程访问）
    private var prefetched: [Int: TTSPayload] = [:]
    private var prefetching = Set<Int>()
    private var watchdog: DispatchWorkItem?
    private var sleepTimer: Timer?
    private var stopAtChapterEnd = false

    private override init() {
        super.init()
        synthesizer.delegate = self
        configureSession()
        setupRemoteCommands()
        setupAudioObservers()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        sleepTimer?.invalidate()
    }

    private func configureSession() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try s.setActive(true)
        } catch { }
    }

    // MARK: - 锁屏 / 控制中心 / 耳机线控

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            if !self.isPlaying { self.resume() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            if self.isPlaying { self.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            if self.isPlaying { self.pause() } else { self.resume() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.next()
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.previous()
            return .success
        }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard isPlaying || !currentLabel.isEmpty else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentLabel.isEmpty ? contextTitle : currentLabel,
            MPMediaItemPropertyArtist: contextTitle,
            MPMediaItemPropertyAlbumTitle: "文言阅 · 听书",
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0
        ]
        if !engineName.isEmpty { info[MPMediaItemPropertyComment] = engineName }
        center.nowPlayingInfo = info
    }

    private func setupAudioObservers() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleInterruption(_:)),
                       name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleRouteChange(_:)),
                       name: AVAudioSession.routeChangeNotification, object: nil)
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        DispatchQueue.main.async {
            switch type {
            case .began:
                if self.isPlaying { self.pause(); self.status = "来电或音频中断，已自动暂停" }
            case .ended:
                let optValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optValue)
                if options.contains(.shouldResume) { self.resume() }
            @unknown default:
                break
            }
        }
    }

    @objc private func handleRouteChange(_ note: Notification) {
        guard let info = note.userInfo,
              let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
        if reason == .oldDeviceUnavailable {
            DispatchQueue.main.async {
                if self.isPlaying { self.pause(); self.status = "耳机已断开，已自动暂停" }
            }
        }
    }

    // MARK: 定时关闭

    func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate(); sleepTimer = nil
        stopAtChapterEnd = false
        guard minutes != 0 else { status = "已关闭定时"; return }
        if minutes < 0 {
            stopAtChapterEnd = true
            status = "将在读完本章后停止"
            return
        }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.sleepTimer = nil
            self.stop()
            self.status = "睡眠定时已到，朗读停止"
        }
        status = "已设置 \(minutes) 分钟后自动停止"
    }

    // MARK: 控制

    /// from: 从第几段开始（用于从上次阅读位置续播）
    func play(items: [SpeechItem], rate: Double, from: Int = 0) {
        guard !items.isEmpty else { return }
        stop()
        self.items = items
        self.rate = max(0.5, min(2.0, rate))
        self.index = max(0, min(from, items.count - 1))
        pausedByUser = false
        configureSession()
        isPlaying = true
        status = "正在启动朗读…"
        playCurrent()
        updateNowPlaying()
    }

    func pause() {
        pausedByUser = true
        cancelWatchdog()
        if let p = audioPlayer, p.isPlaying { p.pause() }
        if synthesizer.isSpeaking { synthesizer.pauseSpeaking(at: .immediate) }
        isPlaying = false
        status = "已暂停"
        updateNowPlaying()
    }

    func resume() {
        pausedByUser = false
        configureSession()
        if let p = audioPlayer, !p.isPlaying { p.play(); isPlaying = true; status = "播放中"; updateNowPlaying(); return }
        if synthesizer.isPaused { synthesizer.continueSpeaking(); isPlaying = true; status = "播放中"; updateNowPlaying(); return }
        // 暂停时若还处于合成阶段：丢弃在途的合成回调（generation+1），重新合成本段
        if phase == .synthesizing { generation += 1 }
        isPlaying = true
        status = "播放中"
        updateNowPlaying()
        playCurrent()
    }

    func stop() {
        generation += 1   // 让旧的合成回调 / delegate 回调全部失效
        cancelWatchdog()
        audioPlayer?.stop(); audioPlayer = nil
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        items = []; index = 0; phase = .idle
        prefetched = [:]; prefetching = []
        isPlaying = false; currentLabel = ""; currentParagraphIndex = -1; status = "未播放"
        updateNowPlaying()
    }

    func setRate(_ r: Double) {
        rate = max(0.5, min(2.0, r))
        audioPlayer?.rate = Float(rate)
        updateNowPlaying()
    }

    func next() {
        cancelWatchdog()
        audioPlayer?.stop(); audioPlayer = nil
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        phase = .idle
        index += 1
        if index >= items.count {
            if stopAtChapterEnd {
                stopAtChapterEnd = false
                stop()
                status = "读完本章，定时停止"
                return
            }
            if AppSettings.shared.autoPlayNextChapter {
                stop()
                NotificationCenter.default.post(name: .wenyanSpeechChapterEnd, object: nil)
                return
            }
            stop()
            status = "播放完毕"
            return
        }
        playCurrent()
    }

    func previous() {
        guard !items.isEmpty else { return }
        cancelWatchdog()
        audioPlayer?.stop(); audioPlayer = nil
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        phase = .idle
        index = index > 0 ? index - 1 : 0
        playCurrent()
    }

    // MARK: 播放链

    private func playCurrent() {
        guard index < items.count else { stop(); status = "播放完毕"; return }
        let item = items[index]
        let g = generation
        // 空段落直接跳过，避免系统合成器收到空串后不发 didFinish 造成永久卡住
        if item.text.trimmed.isEmpty { index += 1; playCurrent(); return }
        phase = .synthesizing
        currentLabel = item.label
        currentParagraphIndex = item.paragraphIndex
        updateNowPlaying()
        // 1) 预取命中：零等待直接出声
        if let ready = prefetched.removeValue(forKey: index) {
            handle(ready, g: g)
            return
        }
        status = "正在合成 · \(item.emotion.rawValue)"
        TTSService.shared.synthesize(text: item.text, emotion: item.emotion, rate: rate) { [weak self] payload in
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.generation == g, !self.pausedByUser, self.isPlaying else { return }
                if let payload = payload { self.handle(payload, g: g) }
                else { self.next() }
            }
        }
        // 2) 合成阶段看门狗：10 秒还没拿到任何结果就跳下一段（正常 3 秒内必有系统语音兜底）
        let idxAtStart = index
        let synthCheck = DispatchWorkItem { [weak self] in
            guard let self = self, self.generation == g, self.isPlaying, !self.pausedByUser,
                  self.phase == .synthesizing, self.index == idxAtStart else { return }
            self.next()
        }
        watchdog = synthCheck
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: synthCheck)
    }

    private func handle(_ payload: TTSPayload, g: Int) {
        guard generation == g, isPlaying, !pausedByUser else { return }
        phase = .playing
        status = "播放中 · \(index + 1)/\(items.count)"
        engineName = TTSService.shared.currentEngineName()
        updateNowPlaying()
        prefetchNext(g: g)
        armStallWatchdog(g: g)
        switch payload {
        case .audio(let data, let ext):
            let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("wenyan_\(index)_\(data.count).\(ext)")
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            do {
                let p = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
                p.delegate = self
                p.enableRate = true
                p.rate = Float(rate)
                p.prepareToPlay()
                audioPlayer = p
                p.play()
            } catch { next() }
        case .system(let text, let r, let pitch, let pause):
            // 系统兜底也优先使用高质量增强中文音色，并做逐句韵律起伏与情感停顿
            let sentences = GuwenPreprocessor.splitSentencesPublic(text).filter { !$0.trimmed.isEmpty }
            guard !sentences.isEmpty else { next(); return }
            let voice = SystemVoice.best()
            let userPitch = AppSettings.shared.speechPitch
            for (i, s) in sentences.enumerated() {
                let u = AVSpeechUtterance(string: s)
                u.voice = voice
                let tail = s.last
                let exclaim = tail == "？" || tail == "！"
                // 固定韵律曲线（等价于轻微正弦起伏）
                let curve: [Double] = [0.0, 0.030, 0.021, -0.006, -0.028, -0.024, 0.004, 0.027]
                let wave = curve[i % curve.count]
                let rate = Float(AVSpeechUtteranceDefaultSpeechRate) * Float(r) * (exclaim ? 1.05 : 1.0)
                u.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             max(AVSpeechUtteranceMinimumSpeechRate, rate))
                u.pitchMultiplier = Float(max(0.5, min(2.0, (pitch + wave + (exclaim ? 0.07 : 0)) * userPitch)))
                u.preUtteranceDelay = i == 0 ? 0.02 : 0.03
                let inner = s.hasSuffix("，") || s.hasSuffix("、")
                u.postUtteranceDelay = i == sentences.count - 1 ? pause
                    : (inner ? pause * 0.32 : pause * 0.68)
                u.volume = 1.0
                synthesizer.speak(u)
            }
        }
    }

    /// 预取：当前段开始播放时，就在后台把下一段合成好，消除段间等待
    private func prefetchNext(g: Int) {
        let nextIdx = index + 1
        guard nextIdx < items.count, prefetched[nextIdx] == nil, !prefetching.contains(nextIdx) else { return }
        prefetching.insert(nextIdx)
        let item = items[nextIdx]
        let rate = self.rate
        TTSService.shared.synthesize(text: item.text, emotion: item.emotion, rate: rate) { [weak self] payload in
            guard let self = self, let payload = payload else { return }
            DispatchQueue.main.async {
                self.prefetching.remove(nextIdx)
                guard self.generation == g else { return }
                self.prefetched[nextIdx] = payload
            }
        }
    }

    /// 播放阶段看门狗：播放中如果既没有音频在放、合成器也不在说，连续 3 秒即强制跳下一段
    private func armStallWatchdog(g: Int) {
        let check = DispatchWorkItem { [weak self] in
            guard let self = self, self.generation == g, self.isPlaying, !self.pausedByUser,
                  self.phase == .playing else { return }
            let audioLive = self.audioPlayer?.isPlaying == true
            let synthLive = self.synthesizer.isSpeaking || self.synthesizer.isPaused
            if !audioLive && !synthLive { self.next(); return }
            self.armStallWatchdog(g: g)   // 仍在正常发声，继续监控
        }
        watchdog = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: check)
    }

    private func cancelWatchdog() {
        watchdog?.cancel(); watchdog = nil
    }

    // MARK: Delegates

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            guard self.phase == .playing, self.audioPlayer === player else { return }
            self.next()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        // 只在本段最后一句结束后进入下一段
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) {
            DispatchQueue.main.async {
                guard self.phase == .playing, !synthesizer.isSpeaking, !synthesizer.isPaused else { return }
                self.next()
            }
        }
    }
}

/// 挑选设备上质量最好的中文系统语音：优先「增强 / premium」音色，其次普通话，最后语言兜底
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
