import Foundation

/// 开源中文音色清单：Kokoro-82M-v1.1-zh（Apache-2.0）/ MeloTTS（MIT）。
/// 通过公开的免 Key 开源推理服务合成；音色 ID 与名称内置在 App 里，无需账号。
enum OpenSourceVoices {
    struct Voice: Identifiable, Hashable {
        let id: String
        let name: String
        let detail: String
    }
    static let all: [Voice] = [
        Voice(id: "zf_001", name: "开源·女声 001", detail: "Kokoro v1.1-zh · 平和叙事，适合经史散文"),
        Voice(id: "zf_017", name: "开源·女声 017", detail: "Kokoro v1.1-zh · 清亮柔和，适合诗词蒙学"),
        Voice(id: "zm_010", name: "开源·男声 010", detail: "Kokoro v1.1-zh · 沉稳醇厚，适合诸子议论"),
        Voice(id: "zm_029", name: "开源·男声 029", detail: "Kokoro v1.1-zh · 低缓内敛，适合悲怆篇章")
    ]
    static func name(_ id: String) -> String { all.first { $0.id == id }?.name ?? "开源·女声 001" }
}

/// 开源语音引擎：调用开源 TTS 模型的公开免 Key 推理端点（异步任务 + 音频下载）。
/// 服务不可达 / 休眠 / 排队超时会自动返回 nil，交由后续 Edge 与系统语音兜底。
final class OpenSourceTTSEngine: TTSEngine {
    let name = "开源中文语音（Kokoro / MeloTTS）"
    static let shared = OpenSourceTTSEngine()
    private let base = "https://vomebook-hitokoto.hf.space/tts"
    private let lock = NSLock()
    private var failures = 0
    private var disabledUntil: TimeInterval = 0

    /// 连续失败后短时间内快速降级，避免开源演示服务休眠时拖慢每段朗读
    private var available: Bool {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince1970 >= disabledUntil
    }
    private func noteFailure() {
        lock.lock(); defer { lock.unlock() }
        failures += 1
        if failures >= 2 { disabledUntil = Date().timeIntervalSince1970 + 300 }
    }
    private func noteSuccess() {
        lock.lock(); defer { lock.unlock() }
        failures = 0; disabledUntil = 0
    }
    private func fail(_ completion: @escaping (TTSPayload?) -> Void) {
        noteFailure(); completion(nil)
    }

    func synthesize(text: String, emotion: Emotion, rate: Double, completion: @escaping (TTSPayload?) -> Void) {
        let s = AppSettings.shared
        guard s.voiceMode == "open", available else { completion(nil); return }
        let speech = GuwenPreprocessor.speechText(for: GuwenPreprocessor.punctuate(text))
        let clipped = String(speech.prefix(700))
        guard clipped.trimmed.nonEmpty else { completion(nil); return }
        let speed = max(0.7, min(1.4, rate))
        let pitch: Int
        switch emotion {
        case .inspired: pitch = 2
        case .tragic, .gloomy: pitch = -2
        default: pitch = 0
        }
        let body: [String: Any] = [
            "text": clipped,
            "voice": s.openVoice,
            "speed": speed,
            "pitch_semitones": pitch,
            "unsupported_policy": "pause"
        ]
        HTTPClient.postJSON(base + "/jobs", body: body, timeout: 10) { [weak self] data, resp in
            guard let self = self else { completion(nil); return }
            guard let d = data, let r = resp, (200...299).contains(r.statusCode),
                  let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let jobId = obj["id"] as? String else { self.fail(completion); return }
            self.poll(jobId, attempt: 0, completion: completion)
        }
    }

    private func poll(_ jobId: String, attempt: Int, completion: @escaping (TTSPayload?) -> Void) {
        guard attempt < 9 else { fail(completion); return }
        HTTPClient.text(base + "/jobs/" + jobId, timeout: 8) { [weak self] body in
            guard let self = self else { completion(nil); return }
            guard let body = body, let d = body.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let state = obj["state"] as? String else { self.fail(completion); return }
            if state == "failed" || state == "expired" { self.fail(completion); return }
            if state == "ready" {
                let rel = (obj["result"] as? [String: Any])?["audio_url"] as? String
                    ?? "/tts/audio/\(jobId).mp3"
                let url = rel.hasPrefix("http") ? rel : "https://vomebook-hitokoto.hf.space" + rel
                HTTPClient.get(url, timeout: 12) { [weak self] data, resp in
                    guard let d = data, let r = resp, (200...299).contains(r.statusCode), d.count > 1024 else {
                        if let s = self { s.fail(completion) } else { completion(nil) }
                        return
                    }
                    self?.noteSuccess()
                    completion(.audio(d, "mp3"))
                }
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.3) {
                self.poll(jobId, attempt: attempt + 1, completion: completion)
            }
        }
    }
}
