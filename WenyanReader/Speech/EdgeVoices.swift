import Foundation

/// 借鉴 angelinekeke/claude-awake-speak 的 8 种微软官方中文音色（MIT）。
/// 该仓库是 Claude Code 的 Python hook（依赖 edge-tts / Python 运行时），iOS 无法直接运行；
/// 但其音色清单、风格标签与 SSML 思路已在 App 内用原生 Swift + WebSocket 完整实现。
struct EdgeVoice: Identifiable, Hashable {
    var id: String
    var name: String
    var detail: String
    /// 该音色确定支持的 mstts:express-as 风格；空数组表示不支持风格标签
    var styles: [String]
}

enum EdgeVoices {
    static let all: [EdgeVoice] = [
        EdgeVoice(id: "zh-CN-YunjianNeural", name: "云健", detail: "男 · 体育解说风，热血激情",
                  styles: ["narration-relaxed", "sports-commentary", "sports-commentary-excited",
                           "excited", "cheerful", "sad", "gloomy", "depressed", "angry", "serious"]),
        EdgeVoice(id: "zh-CN-YunxiNeural", name: "云希", detail: "男 · 小说旁白风，阳光开朗",
                  styles: ["narration-relaxed", "narration", "gentle", "excited", "cheerful",
                           "sad", "gloomy", "depressed", "angry", "fearful", "serious", "chat"]),
        EdgeVoice(id: "zh-CN-YunyangNeural", name: "云扬", detail: "男 · 新闻播报风，专业稳重",
                  styles: ["newscast", "customerservice", "assistant", "chat", "serious"]),
        EdgeVoice(id: "zh-CN-XiaoxiaoNeural", name: "晓晓", detail: "女 · 通用女声，温暖亲切",
                  styles: ["gentle", "cheerful", "excited", "sad", "gloomy", "angry", "fearful",
                           "affectionate", "poetry-reading", "newscast", "chat", "calm", "serious"]),
        EdgeVoice(id: "zh-CN-XiaoyiNeural", name: "晓伊", detail: "女 · 儿童故事风，活泼可爱",
                  styles: ["affectionate", "gentle", "cheerful", "excited", "sad", "gloomy",
                           "depressed", "angry", "fearful", "lyrical", "poetry-reading"]),
        EdgeVoice(id: "zh-CN-YunxiaNeural", name: "云夏", detail: "男 · 少儿男声，少年感",
                  styles: ["cheerful", "gentle", "affectionate", "excited", "sad", "gloomy",
                           "depressed", "angry", "fearful", "serious"]),
        EdgeVoice(id: "zh-CN-liaoning-XiaobeiNeural", name: "晓北", detail: "女 · 辽宁方言，诙谐",
                  styles: []),
        EdgeVoice(id: "zh-CN-shaanxi-XiaoniNeural", name: "晓妮", detail: "女 · 陕西方言，西北味",
                  styles: []),
    ]

    static let defaultId = "zh-CN-YunxiNeural"

    static func voice(_ id: String) -> EdgeVoice {
        all.first { $0.id == id } ?? all[1]
    }

    /// 情感 → 该音色确定可用的风格；方言音色返回 nil（省略 express-as，避免服务端拒绝）
    static func style(for voice: String, emotion: Emotion) -> String? {
        let supported = self.voice(voice).styles
        guard !supported.isEmpty else { return nil }
        let preferred: [String]
        switch emotion {
        case .calm:    preferred = ["narration-relaxed", "gentle", "poetry-reading", "calm"]
        case .inspired: preferred = ["excited", "sports-commentary-excited", "cheerful", "sports-commentary"]
        case .gloomy:  preferred = ["gloomy", "depressed", "sad", "serious"]
        case .tragic:  preferred = ["sad", "gloomy", "depressed"]
        case .neutral: preferred = ["narration-relaxed", "newscast", "chat", "general"]
        }
        return preferred.first { supported.contains($0) } ?? "general"
    }
}
