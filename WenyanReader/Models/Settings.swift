import Foundation
import SwiftUI

/// 全部配置仅保存在设备本地 UserDefaults。
/// 用户填写的 API Key 不会写入代码仓库、日志或构建产物。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    // 翻译引擎：corpus = 权威语料优先（默认）；free = 实验性匿名通道；custom = OpenAI 兼容（用户自填 Key）
    @Published var translationMode: String
    @Published var translationKey: String
    @Published var translationBaseURL: String
    @Published var translationModel: String

    // 朗读引擎：edge = Edge 神经语音；custom = 用户自填的情感 TTS
    @Published var ttsMode: String
    @Published var ttsProvider: String          // elevenlabs / openai-compatible / custom
    @Published var ttsKey: String
    @Published var ttsBaseURL: String
    @Published var ttsModel: String
    @Published var ttsVoice: String

    // 朗读：声音模式 edge = 微软 Edge 官方音色（默认）；open = 开源中文音色；system = iOS 系统语音
    @Published var voiceMode: String
    // 语料未命中时，用免费在线大模型异步精译增强（默认开）
    @Published var onlineEnhance: Bool

    // 阅读与朗读偏好
    @Published var fontSize: Double
    @Published var theme: Int
    @Published var speechMode: Int
    @Published var speechRate: Double
    @Published var speechPitch: Double         // 音调 0.8~1.2（借鉴 edge-tts / ColorTxt）
    @Published var sleepTimerMinutes: Int      // 0 关 / 15 / 30 / 45 / 60 / -1 读完本章停
    @Published var autoPlayNextChapter: Bool   // 跨章自动连播
    @Published var followReadingHighlight: Bool // 边听边读：自动滚动并高亮当前段
    @Published var edgeVoice: String
    @Published var openVoice: String
    // 借鉴子衿古籍阅读器：竖排、简繁、版框界栏
    @Published var verticalReading: Bool
    @Published var scriptMode: Int       // 0 原貌 / 1 简体 / 2 繁体
    @Published var showFrame: Bool

    private init() {
        // 旧版默认 free（匿名小模型）译文不准，升级时自动切到语料库优先
        let saved = d.string(forKey: "tr_mode") ?? "corpus"
        translationMode = saved == "free" ? "corpus" : saved
        translationKey = d.string(forKey: "tr_key") ?? ""
        translationBaseURL = d.string(forKey: "tr_base") ?? "https://api.openai.com/v1"
        translationModel = d.string(forKey: "tr_model") ?? "gpt-4o-mini"
        // 旧版 ttsMode "edge" → "builtin"
        let savedTTS = d.string(forKey: "tts_mode") ?? "builtin"
        ttsMode = savedTTS == "edge" ? "builtin" : savedTTS
        ttsProvider = d.string(forKey: "tts_provider") ?? "elevenlabs"
        ttsKey = d.string(forKey: "tts_key") ?? ""
        ttsBaseURL = d.string(forKey: "tts_base") ?? "https://api.elevenlabs.io/v1"
        ttsModel = d.string(forKey: "tts_model") ?? "eleven_multilingual_v2"
        ttsVoice = d.string(forKey: "tts_voice") ?? ""
        voiceMode = d.string(forKey: "voice_mode") ?? "edge"
        onlineEnhance = d.object(forKey: "online_enhance") as? Bool ?? true
        fontSize = d.object(forKey: "font_size") as? Double ?? 19
        theme = d.object(forKey: "theme") as? Int ?? 0
        speechMode = d.object(forKey: "speech_mode") as? Int ?? 0
        speechRate = d.object(forKey: "speech_rate") as? Double ?? 1.0
        speechPitch = d.object(forKey: "speech_pitch") as? Double ?? 1.0
        sleepTimerMinutes = d.object(forKey: "sleep_timer") as? Int ?? 0
        autoPlayNextChapter = d.object(forKey: "auto_next_chapter") as? Bool ?? true
        followReadingHighlight = d.object(forKey: "follow_reading") as? Bool ?? true
        edgeVoice = d.string(forKey: "edge_voice") ?? EdgeVoices.defaultId
        openVoice = d.string(forKey: "open_voice") ?? "zf_001"
        verticalReading = d.object(forKey: "vertical_reading") as? Bool ?? false
        scriptMode = d.object(forKey: "script_mode") as? Int ?? 0
        showFrame = d.object(forKey: "show_frame") as? Bool ?? false
    }

    func save() {
        d.set(translationMode, forKey: "tr_mode")
        d.set(translationKey, forKey: "tr_key")
        d.set(translationBaseURL, forKey: "tr_base")
        d.set(translationModel, forKey: "tr_model")
        d.set(ttsMode, forKey: "tts_mode")
        d.set(ttsProvider, forKey: "tts_provider")
        d.set(ttsKey, forKey: "tts_key")
        d.set(ttsBaseURL, forKey: "tts_base")
        d.set(ttsModel, forKey: "tts_model")
        d.set(ttsVoice, forKey: "tts_voice")
        d.set(fontSize, forKey: "font_size")
        d.set(theme, forKey: "theme")
        d.set(speechMode, forKey: "speech_mode")
        d.set(speechRate, forKey: "speech_rate")
        d.set(speechPitch, forKey: "speech_pitch")
        d.set(sleepTimerMinutes, forKey: "sleep_timer")
        d.set(autoPlayNextChapter, forKey: "auto_next_chapter")
        d.set(followReadingHighlight, forKey: "follow_reading")
        d.set(edgeVoice, forKey: "edge_voice")
        d.set(voiceMode, forKey: "voice_mode")
        d.set(onlineEnhance, forKey: "online_enhance")
        d.set(openVoice, forKey: "open_voice")
        d.set(verticalReading, forKey: "vertical_reading")
        d.set(scriptMode, forKey: "script_mode")
        d.set(showFrame, forKey: "show_frame")
    }

    var readingTheme: ReadingTheme { ReadingTheme(rawValue: theme) ?? .paper }
    var mode: SpeechMode { SpeechMode(rawValue: speechMode) ?? .original }
    var customTranslationReady: Bool { !translationKey.trimmed.isEmpty }
    var customTTSReady: Bool { !ttsKey.trimmed.isEmpty }

    /// 仅影响显示与朗读文本，不改动原文/译文缓存
    func display(_ text: String) -> String {
        switch scriptMode {
        case 1: return ChineseConverter.toSimplified(text)
        case 2: return ChineseConverter.toTraditional(text)
        default: return text
        }
    }
}
