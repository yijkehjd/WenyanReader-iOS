import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var player: SpeechPlayer
    @State private var saved = false
    @State private var cacheSize: Int64 = 0

    private let providers = ["elevenlabs", "openai-compatible"]

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("翻译引擎"), footer: Text("默认「权威语料优先」：内置 CCTC（MIT）、NiuTrans Classical-Modern、BangBOOM/Classical-Chinese 共 8.6 万组句子级古译今对照，命中即用人工整理译文，零 Key、离线、即时返回。语料未命中的段落先显示本机初译，随后由免费在线大模型异步精译并自动替换（带质量门禁，限流时静默保留本机译文）。想要完全不出网可关闭「在线精译增强」。")) {
                    Picker("引擎", selection: $settings.translationMode) {
                        Text("权威语料优先（推荐）").tag("corpus")
                        Text("仅本机语料（完全离线）").tag("offline")
                        Text("自定义 OpenAI 兼容").tag("custom")
                    }
                    if settings.translationMode == "corpus" {
                        Toggle("在线精译增强（免费、无需 Key）", isOn: $settings.onlineEnhance)
                    }
                    HStack {
                        Text("已内置权威对照"); Spacer()
                        Text("\(LocalTranslationEngine.shared.corpusCount) 组").foregroundColor(.secondary).font(.caption)
                    }
                    HStack {
                        Text("按需扩展平行语料"); Spacer()
                        Text("\(ParallelCorpusService.shared.catalogCount) 部 / 约 96 万句").foregroundColor(.secondary).font(.caption)
                    }
                    if settings.translationMode == "custom" {
                        SecureField("API Key", text: $settings.translationKey)
                        TextField("Base URL", text: $settings.translationBaseURL).keyboardType(.URL).autocapitalization(.none)
                        TextField("模型名", text: $settings.translationModel).autocapitalization(.none)
                    }
                }

                Section(header: Text("朗读声音"), footer: Text("想用微软音色：首选声音选「微软 Edge 音色」，再在下面挑一个音色即可（晓晓最自然，云希适合旁白，云健热血，云扬像新闻播音）。所有在线声音失败时自动回退 iOS 系统增强语音，断网也能朗读。")) {
                    Picker("首选声音", selection: $settings.voiceMode) {
                        Text("微软 Edge 音色（推荐）").tag("edge")
                        Text("开源中文音色（Kokoro / MeloTTS）").tag("open")
                        Text("iOS 系统语音（离线）").tag("system")
                    }
                    if settings.voiceMode == "edge" {
                        Picker("Edge 音色", selection: $settings.edgeVoice) {
                            ForEach(EdgeVoices.all, id: \.id) { v in
                                Text("\(v.name) · \(v.detail)").tag(v.id)
                            }
                        }
                    }
                    if settings.voiceMode == "open" {
                        Picker("开源音色", selection: $settings.openVoice) {
                            ForEach(OpenSourceVoices.all, id: \.id) { v in
                                Text("\(v.name) · \(v.detail)").tag(v.id)
                            }
                        }
                    }
                    Button {
                        player.contextTitle = "文言阅 · 音色试听"
                        player.play(items: [SpeechItem(text: "子曰：学而时习之，不亦说乎？有朋自远方来，不亦乐乎？",
                                                       emotion: .calm, label: "音色试听",
                                                       paragraphIndex: -1)],
                                    rate: settings.speechRate)
                    } label: { Label("试听当前音色", systemImage: "speaker.wave.2") }
                }

                Section(header: Text("进阶：自定义情感 TTS（可选）"), footer: Text("不填 Key 时用上面的内置声音即可。填入 Key 可切换 ElevenLabs、豆包语音、MiniMax Speech、Qwen3-TTS 等情感 TTS，无需重新编译。")) {
                    Picker("进阶引擎", selection: $settings.ttsMode) {
                        Text("使用内置声音").tag("builtin")
                        Text("自定义情感 TTS").tag("custom")
                    }
                    if settings.ttsMode == "custom" {
                        Picker("服务商", selection: $settings.ttsProvider) {
                            Text("ElevenLabs").tag("elevenlabs")
                            Text("OpenAI 兼容（豆包/MiniMax/Qwen3-TTS）").tag("openai-compatible")
                        }
                        SecureField("API Key", text: $settings.ttsKey)
                        TextField("Base URL", text: $settings.ttsBaseURL).keyboardType(.URL).autocapitalization(.none)
                        TextField("模型名", text: $settings.ttsModel).autocapitalization(.none)
                        TextField("音色 ID / Voice", text: $settings.ttsVoice).autocapitalization(.none)
                    }
                }

                Section(header: Text("朗读偏好"), footer: Text("支持锁屏 / 控制中心播放控制与耳机线控；来电、拔耳机自动暂停。已合成音频按「音色+语速」缓存在本机，重听零流量，断网可用。")) {
                    Picker("朗读模式", selection: $settings.speechMode) {
                        ForEach(SpeechMode.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }
                    HStack { Text("语速"); Slider(value: $settings.speechRate, in: 0.5...2.0, step: 0.05); Text(String(format: "%.2fx", settings.speechRate)).font(.caption) }
                    HStack { Text("音调"); Slider(value: $settings.speechPitch, in: 0.8...1.2, step: 0.02); Text(String(format: "%.2f", settings.speechPitch)).font(.caption) }
                    Picker("睡眠定时", selection: $settings.sleepTimerMinutes) {
                        Text("关闭").tag(0)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("45 分钟").tag(45)
                        Text("60 分钟").tag(60)
                        Text("读完本章停").tag(-1)
                    }
                    .onChange(of: settings.sleepTimerMinutes) { player.setSleepTimer(minutes: $0) }
                    Toggle("跨章自动连播", isOn: $settings.autoPlayNextChapter)
                    Toggle("边听边读高亮", isOn: $settings.followReadingHighlight)
                    HStack {
                        Text("本机音频缓存")
                        Spacer()
                        Text(String(format: "%.1f MB", Double(cacheSize) / 1048576))
                            .font(.caption).foregroundColor(.secondary)
                        Button("清理") {
                            SpeechAudioCache.shared.clearAll()
                            cacheSize = 0
                        }.font(.caption)
                    }
                }

                Section(header: Text("阅读外观")) {
                    HStack { Text("字号"); Slider(value: $settings.fontSize, in: 14...30, step: 1); Text("\(Int(settings.fontSize))").font(.caption) }
                    Picker("主题", selection: $settings.theme) {
                        ForEach(ReadingTheme.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }
                    Toggle("右起竖排阅读", isOn: $settings.verticalReading)
                    Picker("简繁显示", selection: $settings.scriptMode) {
                        Text("原貌").tag(0)
                        Text("简体").tag(1)
                        Text("繁体").tag(2)
                    }.pickerStyle(.segmented)
                    Toggle("版框界栏（朱丝栏）", isOn: $settings.showFrame)
                }

                Section {
                    Button { settings.save(); saved = true } label: { Label("保存设置", systemImage: "checkmark.circle") }
                    if saved { Text("已保存到本机").font(.caption).foregroundColor(.green) }
                }

                Section(header: Text("关于与合规"), footer: Text("用户填写的 Key 仅保存在设备本地（UserDefaults），不会写入代码仓库、日志或构建产物。书源与内容仅供个人学习阅读，不内置任何盗版内容；免费公共接口无 SLA，已做失败降级与离线兜底。巨魔不是完整越狱，不支持 APNs 推送、App Store 上架与 launchd 守护进程。")) {
                    HStack { Text("版本"); Spacer(); Text("1.0.0 · TrollStore IPA").foregroundColor(.secondary) }
                    HStack { Text("最低系统"); Spacer(); Text("iOS 15+").foregroundColor(.secondary) }
                }
            }
            .navigationTitle("设置")
            .onAppear { cacheSize = SpeechAudioCache.shared.sizeBytes() }
            .onDisappear { settings.save() }
        }
    }
}
