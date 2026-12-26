import Foundation
import CryptoKit

enum TTSPayload {
    case audio(Data, String)                     // 音频数据 + 扩展名
    case system(text: String, rate: Double, pitch: Double, pause: Double)
}

protocol TTSEngine: AnyObject {
    var name: String { get }
    func synthesize(text: String, emotion: Emotion, rate: Double, completion: @escaping (TTSPayload?) -> Void)
}

// MARK: - Edge TTS 的 Sec-MS-GEC v2 签名（2026 年起服务端要求）

enum SecMsGec {
    static let clientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    static let chromium = "143.0.3650.75"

    private static func rol16(_ x: UInt32) -> UInt32 { (x << 16) | (x >> 16) }
    private static func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }
    private static func swapTerm(_ word: UInt32, _ key: UInt32, _ a: UInt32, _ b: UInt32, _ c: UInt32) -> UInt32 {
        let sum = (word &* key) &+ (rol16(word) &* a)
        let product = rol16(sum) &* b
        return (rol16(product) &* c) &+ product
    }
    private static func mixTerm(_ value: UInt32, _ m: [UInt32]) -> UInt32 {
        var v = value
        for x in m { v = rol16(v) &* x }
        return v
    }

    static func generate() -> String {
        let seconds = UInt64(Date().timeIntervalSince1970) + 11644473600
        let ticks = (seconds - seconds % 300) * 10_000_000
        let message = Array("Copyright (C) Microsoft Corporation. All rights reserved.\(ticks)\(clientToken)".utf8)
        let digest = [UInt8](SHA256.hash(data: message))
        var padded = [UInt8](repeating: 0, count: (message.count + 7) / 8 * 8)
        padded.replaceSubrange(0..<message.count, with: message)
        let firstKey = le32(digest, 0) | 1
        let secondKey = le32(digest, 4) | 1
        var swapSum: UInt32 = 0, lastSwap: UInt32 = 0, mix: UInt32 = 0, mixSum: UInt32 = 0
        var o = 0
        while o < padded.count {
            let w1 = le32(padded, o), w2 = le32(padded, o + 4)
            let s1 = swapTerm(w1, firstKey, 0xef0569fb, 0x76f50f34, 0xc3efea97)
            lastSwap = swapTerm(w2, secondKey, 0xc31713db, 0x1881ce3c, 0x35bd1ec9)
            swapSum = swapSum &+ s1 &+ lastSwap
            mix = mixTerm((mix &+ w1) &* firstKey, [0xcf98b111, 0x87085b9f, 0x12ceb96d, 0x257e1d83])
            mixSum = mixSum &+ mix
            mix = mixTerm((mix &+ w2) &* secondKey, [0xa27416f5, 0xd38396ff, 0x7c932b89, 0xbfa49f69])
            mixSum = mixSum &+ mix
            o += 8
        }
        func hexLE(_ v: UInt32) -> String {
            let b: [UInt8] = [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]
            return b.map { String(format: "%02x", $0) }.joined()
        }
        let check = hexLE(lastSwap ^ mix) + hexLE(swapSum ^ mixSum)
        let body = digest.map { String(format: "%02x", $0) }.joined()
        return (check + "-" + body).uppercased()
    }
}

// MARK: - Edge 神经语音（WebSocket + SSML 情感 / 语速 / 停顿 / 重音 / 语调）

final class EdgeTTSEngine: TTSEngine {
    let name = "Edge 神经语音（SSML 情感）"
    static let shared = EdgeTTSEngine()

    func synthesize(text: String, emotion: Emotion, rate: Double, completion: @escaping (TTSPayload?) -> Void) {
        let s = AppSettings.shared
        let conn = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let urlStr = "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1?TrustedClientToken=\(SecMsGec.clientToken)&ConnectionId=\(conn)&Sec-MS-GEC=\(SecMsGec.generate())&Sec-MS-GEC-Version=2-\(SecMsGec.chromium)"
        guard let url = URL(string: urlStr) else { completion(nil); return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", forHTTPHeaderField: "Origin")
        req.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0", forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        let task = URLSession.shared.webSocketTask(with: req)
        let ssml = GuwenPreprocessor.ssml(text: text, emotion: emotion, rate: rate, voice: s.edgeVoice, pitch: s.speechPitch)
        let config = "{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":{\"sentenceBoundaryEnabled\":false,\"wordBoundaryEnabled\":false},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}"
        let configFrame = "X-Timestamp:\(ISO8601DateFormatter().string(from: Date()))\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n\(config)"
        let ssmlFrame = "X-RequestId:\(conn)\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:\(ISO8601DateFormatter().string(from: Date()))Z\r\nPath:ssml\r\n\r\n\(ssml)"

        let lock = NSLock()
        var finished = false
        var audio = Data()
        func finish(_ payload: TTSPayload?) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true; lock.unlock()
            task.cancel(with: .normalClosure, reason: nil)
            completion(payload)
        }
        task.resume()
        DispatchQueue.global().asyncAfter(deadline: .now() + 18) { finish(nil) }

        func receiveNext() {
            task.receive { result in
                switch result {
                case .success(.string(let str)):
                    if str.contains("Path:turn.end") {
                        lock.lock(); let has = !audio.isEmpty; lock.unlock()
                        finish(has ? .audio(audio, "mp3") : nil)
                    } else { receiveNext() }
                case .success(.data(let d)):
                    let b = [UInt8](d)
                    if b.count >= 2 {
                        let hl = (Int(b[0]) << 8) | Int(b[1])
                        if 2 + hl < b.count {
                            let header = String(bytes: b[2..<(2 + hl)], encoding: .utf8) ?? ""
                            if header.contains("Path:audio") {
                                lock.lock(); audio.append(contentsOf: b[(2 + hl)...]); lock.unlock()
                            }
                        }
                    }
                    receiveNext()
                case .failure:
                    finish(nil)
                @unknown default:
                    finish(nil)
                }
            }
        }

        task.send(.string(configFrame)) { err in
            if err != nil { finish(nil); return }
            task.send(.string(ssmlFrame)) { err2 in
                if err2 != nil { finish(nil); return }
                receiveNext()
            }
        }
    }
}

// MARK: - 备用免费通道：Pollinations 音频模型（免 Key）

final class PollinationsAudioTTSEngine: TTSEngine {
    let name = "Pollinations 免费音频"
    static let shared = PollinationsAudioTTSEngine()

    func synthesize(text: String, emotion: Emotion, rate: Double, completion: @escaping (TTSPayload?) -> Void) {
        let t = GuwenPreprocessor.speechText(for: text)
        let encoded = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t
        let voice = "alloy"
        let url = "https://text.pollinations.ai/\(encoded)?model=openai-audio&voice=\(voice)"
        HTTPClient.get(url, timeout: 15) { data, resp in
            guard let d = data, let r = resp, (200...299).contains(r.statusCode), d.count > 1024,
                  let type = r.value(forHTTPHeaderField: "Content-Type"), type.contains("audio") else {
                completion(nil); return
            }
            completion(.audio(d, type.contains("wav") ? "wav" : "mp3"))
        }
    }
}

// MARK: - 系统语音合成（最终兜底，支持情感 rate/pitch/停顿）

final class SystemTTSEngine: TTSEngine {
    let name = "iOS 系统语音（离线兜底）"
    static let shared = SystemTTSEngine()

    func synthesize(text: String, emotion: Emotion, rate: Double, completion: @escaping (TTSPayload?) -> Void) {
        let pitch: Double
        let boost: Double
        let pause: Double
        switch emotion {
        case .inspired: pitch = 1.18; boost = 1.12; pause = 0.18
        case .tragic: pitch = 0.88; boost = 0.90; pause = 0.45
        case .gloomy: pitch = 0.94; boost = 0.95; pause = 0.36
        case .calm: pitch = 1.02; boost = 0.96; pause = 0.30
        case .neutral: pitch = 1.0; boost = 1.0; pause = 0.26
        }
        completion(.system(text: GuwenPreprocessor.speechText(for: text),
                           rate: rate * boost, pitch: pitch * AppSettings.shared.speechPitch, pause: pause))
    }
}

// MARK: - 用户自填 Key 的第一梯队情感 TTS（可插拔，无需重编译）

final class CustomHTTPTTSEngine: TTSEngine {
    var name: String { "自定义情感 TTS（\(AppSettings.shared.ttsProvider)）" }
    static let shared = CustomHTTPTTSEngine()

    func synthesize(text: String, emotion: Emotion, rate: Double, completion: @escaping (TTSPayload?) -> Void) {
        let s = AppSettings.shared
        guard s.customTTSReady else { completion(nil); return }
        var base = s.ttsBaseURL.trimmed
        if base.hasSuffix("/") { base = String(base.dropLast()) }
        let speech = GuwenPreprocessor.speechText(for: GuwenPreprocessor.punctuate(text))
        let body: [String: Any]
        let url: String
        var headers: [String: String] = [:]
        if s.ttsProvider == "elevenlabs" {
            let voice = s.ttsVoice.trimmed.isEmpty ? "21m00Tcm4TlvDq8ikWAM" : s.ttsVoice.trimmed
            url = base.hasSuffix("/text-to-speech/\(voice)") ? base : "https://api.elevenlabs.io/v1/text-to-speech/\(voice)"
            headers["xi-api-key"] = s.ttsKey
            headers["Accept"] = "audio/mpeg"
            body = ["text": speech, "model_id": s.ttsModel,
                    "voice_settings": ["stability": 0.4, "similarity_boost": 0.8, "style": emotion == .tragic ? 0.7 : 0.35]]
        } else {
            // 豆包语音 / MiniMax Speech / Qwen3-TTS / 任意 OpenAI 兼容 /audio/speech
            url = base.hasSuffix("/audio/speech") ? base : base + "/audio/speech"
            headers["Authorization"] = "Bearer \(s.ttsKey)"
            headers["Accept"] = "audio/mpeg"
            body = ["model": s.ttsModel, "voice": s.ttsVoice.trimmingCharacters(in: .whitespaces).isEmpty ? "alloy" : s.ttsVoice,
                    "input": speech, "speed": rate, "emotion": emotion.rawValue]
        }
        HTTPClient.postJSON(url, body: body, headers: headers, timeout: 25) { data, resp in
            guard let d = data, let r = resp, (200...299).contains(r.statusCode) else { completion(nil); return }
            let type = r.value(forHTTPHeaderField: "Content-Type") ?? ""
            if type.contains("audio") && d.count > 512 { completion(.audio(d, type.contains("wav") ? "wav" : "mp3")); return }
            // 兼容返回 JSON（base64 音频或下载地址）的服务商
            if let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                if let b64 = (obj["audio"] as? String) ?? (obj["data"] as? String),
                   let audio = Data(base64Encoded: b64) { completion(.audio(audio, "mp3")); return }
                if let link = (obj["url"] as? String) ?? (obj["audio_url"] as? String) {
                    HTTPClient.get(link, headers: headers, timeout: 20) { d2, _ in
                        if let d2 = d2, d2.count > 512 { completion(.audio(d2, "mp3")) } else { completion(nil) }
                    }
                    return
                }
            }
            completion(nil)
        }
    }
}

/// 一次性回调：并发引擎竞速时只允许第一个有效结果生效
private final class TTSOnce {
    private let lock = NSLock()
    private var done = false
    private let completion: (TTSPayload?) -> Void
    init(_ completion: @escaping (TTSPayload?) -> Void) { self.completion = completion }
    func finish(_ payload: TTSPayload?) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        lock.unlock()
        completion(payload)
    }
}

/// TTS 调度：首选引擎先发（1.2 秒优先窗口），其余在线引擎并发竞速，3 秒硬超时系统语音兜底。
/// 「粘性引擎」：第一个成功的在线引擎会在后续段落优先使用，音色一致且省去每段重新竞速；
/// 失败一次即解除粘性，重新竞速。配合 SpeechPlayer 的预取，段与段之间没有可感知的停顿。
final class TTSService {
    static let shared = TTSService()
    private let lock = NSLock()
    private var sticky: TTSEngine?
    private var engineName = "iOS 系统语音"

    /// 按用户选择的声音模式构建引擎链
    private func chain() -> [TTSEngine] {
        let s = AppSettings.shared
        var list: [TTSEngine] = []
        if s.ttsMode == "custom", s.customTTSReady { list.append(CustomHTTPTTSEngine.shared) }
        switch s.voiceMode {
        case "open":
            list.append(OpenSourceTTSEngine.shared)
            list.append(EdgeTTSEngine.shared)
        case "system":
            return list
        default: // edge（默认）
            list.append(EdgeTTSEngine.shared)
            list.append(PollinationsAudioTTSEngine.shared)
        }
        return list
    }

    func currentEngineName() -> String {
        lock.lock(); defer { lock.unlock() }
        return engineName
    }

    func synthesize(text: String, emotion: Emotion, rate: Double, completion: @escaping (TTSPayload?) -> Void) {
        let once = TTSOnce(completion)
        let cache = SpeechAudioCache.shared
        let cacheKey = cache.key(text: text, emotion: emotion, rate: rate)
        // 0) 已缓存音频直接出声：断网可用、零流量、零等待（离线音色等价实现）
        if let data = cache.data(for: cacheKey) {
            lock.lock(); engineName = "本地音频缓存"; sticky = nil; lock.unlock()
            once.finish(.audio(data, "mp3"))
            return
        }
        let fallback = {
            self.lock.lock(); self.engineName = "iOS 系统语音"; self.sticky = nil; self.lock.unlock()
            SystemTTSEngine.shared.synthesize(text: text, emotion: emotion, rate: rate) { once.finish($0) }
        }
        var engines = chain()
        lock.lock(); let st = sticky; lock.unlock()
        if let st = st, let i = engines.firstIndex(where: { $0 === st }) {
            engines.remove(at: i)
            engines.insert(st, at: 0)
        }
        if engines.isEmpty { fallback(); return }
        func fire(_ e: TTSEngine) {
            e.synthesize(text: text, emotion: emotion, rate: rate) { payload in
                guard let payload = payload else {
                    // 首选（粘性）引擎失败即解除偏好，下一段重新竞速
                    self.lock.lock()
                    if self.sticky === e { self.sticky = nil }
                    self.lock.unlock()
                    return
                }
                if case .audio(let data, _) = payload {
                    DispatchQueue.global(qos: .utility).async { cache.store(data, for: cacheKey) }
                }
                self.lock.lock(); self.sticky = e; self.engineName = e.name; self.lock.unlock()
                once.finish(payload)
            }
        }
        fire(engines[0])
        if engines.count > 1 {
            let rest = Array(engines.dropFirst())
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) {
                for e in rest { fire(e) }
            }
        }
        // 在线服务不可达 / 排队时，3 秒后用离线系统语音立即起播，绝不空等
        DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) { fallback() }
    }

    /// 章节预下载：只补齐尚未缓存的段落音频，供离线收听（借鉴 candela / legadoC 批量缓存）
    func prefetch(text: String, emotion: Emotion, rate: Double, completion: ((Bool) -> Void)? = nil) {
        let cache = SpeechAudioCache.shared
        let key = cache.key(text: text, emotion: emotion, rate: rate)
        if cache.data(for: key) != nil { completion?(true); return }
        synthesize(text: text, emotion: emotion, rate: rate) { payload in
            if case .audio = payload { completion?(true) } else { completion?(false) }
        }
    }
}
