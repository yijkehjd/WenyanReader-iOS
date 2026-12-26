import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var saved = false

    private let providers = ["elevenlabs", "openai-compatible"]

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("翻译引擎"), footer: Text("默认「权威语料优先」：内置 CCTC（MIT）、NiuTrans Classical-Modern、BangBOOM/Classical-Chinese 的句子级古译今对照，命中即用人工整理译文，零 Key、离线、即时返回；并按书名按需扩展 96 万句平行语料。匿名小模型通道翻译不准，已默认停用（可手动开启，且加了质量门禁）。填入 Key 可切换自定义大模型精译。")) {
                    Picker("引擎", selection: $settings.translationMode) {
                        Text("权威语料优先（推荐）").tag("corpus")
                        Text("实验性免费匿名通道").tag("free")
                        Text("自定义 OpenAI 兼容").tag("custom")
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

                Section(header: Text("开源中文语音"), footer: Text("内置开源中文音色（Kokoro-82M-v1.1-zh / Apache-2.0、MeloTTS / MIT）的免 Key 公开推理通道。演示服务休眠或超时会自动快速降级到 Edge 神经语音与 iOS 系统增强音色，不影响朗读。")) {
                    Toggle("优先使用开源中文音色", isOn: $settings.openTTSEnabled)
                    Picker("开源音色", selection: $settings.openVoice) {
                        ForEach(OpenSourceVoices.all, id: \.id) { v in
                            Text("\(v.name) · \(v.detail)").tag(v.id)
                        }
                    }.disabled(!settings.openTTSEnabled)
                }

                Section(header: Text("朗读引擎"), footer: Text("内置 claude-awake-speak（MIT）整理的 8 种微软官方中文音色，按音色自动匹配 express-as 风格（小说旁白 / 体育解说 / 新闻播报 / 诗词朗读等），配合 SSML 情感、停顿、重音与语调控制；方言音色自动省略风格标签以免合成失败。断网或失败回退 iOS 系统增强中文语音。填入 Key 可切换 ElevenLabs、豆包语音、MiniMax Speech、Qwen3-TTS 等情感 TTS。")) {
                    Picker("引擎", selection: $settings.ttsMode) {
                        Text("Edge 神经语音（免费）").tag("edge")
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
                    } else {
                        Picker("Edge 音色", selection: $settings.edgeVoice) {
                            ForEach(EdgeVoices.all, id: \.id) { v in
                                Text("\(v.name) · \(v.detail)").tag(v.id)
                            }
                        }
                    }
                }

                Section(header: Text("朗读偏好")) {
                    Picker("朗读模式", selection: $settings.speechMode) {
                        ForEach(SpeechMode.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }
                    HStack { Text("语速"); Slider(value: $settings.speechRate, in: 0.5...2.0, step: 0.05); Text(String(format: "%.2fx", settings.speechRate)).font(.caption) }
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
            .onDisappear { settings.save() }
        }
    }
}
