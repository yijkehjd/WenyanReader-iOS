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
                Section(footer: Text("仅支持声明式规则子集（CSS / XPath / JSONPath / 正则替换），不执行任何 JS；书源与内容仅供个人学习阅读。首次启动会自动联网拉取内置公开订阅。")) {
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
