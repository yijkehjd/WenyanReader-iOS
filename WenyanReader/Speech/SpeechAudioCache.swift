import Foundation
import CryptoKit

/// 合成音频持久化缓存（借鉴 legadoC「TTS 音频批量缓存离线下载」与 candela「章节预下载 / 断网自动降级」）
/// 键 = 文本 + 当前音色签名 + 语速 + 情感 的 SHA256，因此换音色、调语速不会串音，
/// 同一段重听 / 离线复听直接读本地 mp3，零流量、零等待。
final class SpeechAudioCache {
    static let shared = SpeechAudioCache()

    private let dir: URL
    private let lock = NSLock()
    private let maxBytes = 120 * 1024 * 1024   // 120 MB 上限，超出按最旧文件淘汰

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("wenyan-tts-audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// 当前声音配置签名：音色或语速变化时自动失效旧缓存
    var voiceSignature: String {
        let s = AppSettings.shared
        switch s.voiceMode {
        case "open": return "open|\(s.openVoice)"
        case "system": return "system"
        default: return "edge|\(s.edgeVoice)"
        }
    }

    func key(text: String, emotion: Emotion, rate: Double) -> String {
        let raw = "v2|\(voiceSignature)|\(String(format: "%.2f", rate))|\(String(format: "%.2f", AppSettings.shared.speechPitch))|\(emotion.rawValue)|\(text)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func data(for key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return try? Data(contentsOf: dir.appendingPathComponent(key + ".mp3"))
    }

    func store(_ data: Data, for key: String) {
        guard !data.isEmpty else { return }
        lock.lock()
        try? data.write(to: dir.appendingPathComponent(key + ".mp3"), options: .atomic)
        lock.unlock()
        purgeIfNeeded()
    }

    func sizeBytes() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        return (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]))
            .map { files in
                files.reduce(Int64(0)) { sum, url in
                    sum + ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { Int64($0) } ?? 0)
                }
            } ?? 0
    }

    func clearAll() {
        lock.lock(); defer { lock.unlock() }
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in files { try? FileManager.default.removeItem(at: f) }
    }

    private func purgeIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        let total = files.reduce(Int64(0)) { sum, url in
            sum + ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { Int64($0) } ?? 0)
        }
        guard total > maxBytes else { return }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return da < db
        }
        var remain = total
        for f in sorted where remain > maxBytes * 3 / 4 {
            let sz = Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            if FileManager.default.isDeletableFile(atPath: f.path) {
                try? FileManager.default.removeItem(at: f)
                remain -= sz
            }
        }
    }
}
