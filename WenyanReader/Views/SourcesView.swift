import SwiftUI
import UniformTypeIdentifiers

struct SourcesView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var newSubscription = ""
    @State private var message = ""
    @State private var refreshing = false
    @State private var showImport = false

    private var custom: [String] { BookSourceManager.shared.customSubscriptions }

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("订阅")) {
                    HStack {
                        TextField("添加自定义书源订阅地址", text: $newSubscription)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.URL).autocapitalization(.none)
                        Button("添加") {
                            BookSourceManager.shared.addSubscription(newSubscription)
                            newSubscription = ""
                            message = "已添加订阅，可点「刷新订阅」立即拉取"
                        }.buttonStyle(.bordered).disabled(newSubscription.trimmed.isEmpty)
                    }
                    Button {
                        refreshing = true
                        store.refreshSources { msg in message = msg; refreshing = false }
                    } label: {
                        HStack { Label("刷新订阅（含镜像 / 去重 / 失效检测）", systemImage: "arrow.triangle.2.circlepath"); if refreshing { Spacer(); ProgressView() } }
                    }
                    Button { showImport = true } label: { Label("导入本地书源文件", systemImage: "square.and.arrow.down") }
                    if !message.isEmpty { Text(message).font(.caption).foregroundColor(.secondary) }
                }
                if !custom.isEmpty {
                    Section(header: Text("自定义订阅")) {
                        ForEach(custom, id: \.self) { u in
                            Text(u).font(.caption).lineLimit(1)
                                .swipeActions { Button(role: .destructive) { BookSourceManager.shared.removeSubscription(u) } label: { Label("删除", systemImage: "trash") } }
                        }
                    }
                }
                Section(header: Text("书源 · \(store.sources.count) 个（含脚本的高风险源已过滤）")) {
                    ForEach(store.sources) { s in
                        HStack {
                            Toggle("", isOn: Binding(
                                get: { s.enabled },
                                set: { store.setSourceEnabled(s.id, $0) }))
                                .labelsHidden()
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.name).font(.subheadline).lineLimit(1)
                                Text(s.group.isEmpty ? s.url : "\(s.group) · \(s.url)")
                                    .font(.caption2).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Circle().fill(s.healthy ? .green : .orange).frame(width: 8, height: 8)
                        }
                        .swipeActions { Button(role: .destructive) { store.removeSource(s.id) } label: { Label("删除", systemImage: "trash") } }
                    }
                }
                Section(header: Text("内置古籍库与官方平台通道")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("中华古籍库 · 殆知阁").font(.subheadline)
                        Text("已内置 \(GuWenService.shared.catalogCount) 部古籍书目索引（十藏 / 187 个子类）。仅存书名与分类，正文按需分页联网读取，保留原仓库署名，不打包任何正文。搜到后可直接加入书架、逐段译文与连续听书。")
                            .font(.caption2).foregroundColor(.secondary)
                        Button {
                            if let url = URL(string: "https://github.com/lhw828/GuWen") { UIApplication.shared.open(url) }
                        } label: { Label("打开中华古籍库开源仓库", systemImage: "safari") }
                    }.padding(.vertical, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("识典古籍 · 官方网页阅读").font(.subheadline)
                        Text("已内置 \(ShidianGujiService.shared.indexCount) 条公开搜索索引（含 \(ShidianGujiService.shared.bookCount) 部书名）。站内 5 万余部古籍的正文受整理版权与 robots 规则保护，不批量抓取；在 App 内搜到后一键跳转官方网页阅读。")
                            .font(.caption2).foregroundColor(.secondary)
                        Button {
                            if let url = URL(string: ShidianGujiService.officialURL) { UIApplication.shared.open(url) }
                        } label: { Label("打开识典古籍官网", systemImage: "safari") }
                    }.padding(.vertical, 2)
                }
                Section(header: Text("翻译语料与语音来源")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("权威古译今对照 · 已内置").font(.subheadline)
                        Text("内置 \(LocalTranslationEngine.shared.corpusCount) 组句子级权威译文，来自 Scagin/CCTC（MIT，史记/论语/中庸）、NiuTrans Classical-Modern（CC0）、BangBOOM/Classical-Chinese（GPL-3.0，句级节选）；另有 \(ParallelCorpusService.shared.catalogCount) 部约 96 万句平行语料按书名按需联网检索。命中即用人工整理译文，不再依赖会乱译的匿名小模型。")
                            .font(.caption2).foregroundColor(.secondary)
                        Button {
                            if let url = URL(string: "https://github.com/Scagin/CCTC") { UIApplication.shared.open(url) }
                        } label: { Label("打开 CCTC 语料库", systemImage: "safari") }
                        Button {
                            if let url = URL(string: "https://github.com/BangBOOM/Classical-Chinese") { UIApplication.shared.open(url) }
                        } label: { Label("打开 Classical-Chinese 平行语料库", systemImage: "safari") }
                    }.padding(.vertical, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("朗读音色 · 已内置").font(.subheadline)
                        Text("借鉴 angelinekeke/claude-awake-speak（MIT）整理的 8 种微软官方中文音色（云健/云希/云扬/晓晓/晓伊/云夏/晓北/晓妮），按音色自动匹配小说旁白、体育解说、新闻播报等表达风格。原仓库是依赖 Python 与 edge-tts 的 Claude Code 插件，无法在 iOS 直接运行；App 内已用原生 Swift + WebSocket + SSML 实现同等能力，可在「设置 → 朗读引擎」切换音色。")
                            .font(.caption2).foregroundColor(.secondary)
                    }.padding(.vertical, 2)
                }
                Section(footer: Text("仅支持声明式规则子集（CSS / XPath / JSONPath / 正则替换），不执行任何 JS；书源与内容仅供个人学习阅读。默认启用内置公版古籍通道，网络小说订阅与小说类结果已按偏好过滤；平行语料仅作句子级对照检索，保留原仓库署名与许可声明。")) {
                    EmptyView()
                }
            }
            .navigationTitle("书源管理")
            .fileImporter(isPresented: $showImport, allowedContentTypes: [.json, .text, .item], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first, let data = try? Data(contentsOf: url) {
                    let (list, count) = BookSourceManager.shared.importSources(data: data, into: store.sources)
                    store.replaceSources(list)
                    message = "已导入 \(count) 个合规书源"
                }
            }
        }
    }
}
