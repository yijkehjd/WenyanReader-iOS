import SwiftUI
import UniformTypeIdentifiers

struct AddBookView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var store: LibraryStore
    @State private var keyword = ""
    @State private var hits: [SearchHit] = []
    @State private var message = "输入书名即可联网搜索；内置公版通道在没有任何书源时也可用。"
    @State private var searching = false
    @State private var addingId: String?
    @State private var showFileImport = false
    @State private var showSourceImport = false

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("书名直搜加书")) {
                    HStack {
                        TextField("例如：道德经 / 论语 / 史记", text: $keyword)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.search)
                            .onSubmit { search() }
                        Button("搜索") { search() }.buttonStyle(.borderedProminent).disabled(searching || keyword.trimmed.isEmpty)
                    }
                    if searching { HStack { ProgressView(); Text("正在聚合多个书源…").font(.caption).foregroundColor(.secondary) } }
                }
                if !hits.isEmpty {
                    Section(header: Text("搜索结果 · \(hits.count)")) {
                        ForEach(hits) { hit in
                            Button {
                                add(hit)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(hit.title).font(.headline).foregroundColor(.primary)
                                        Text("\(hit.author.isEmpty ? "佚名" : hit.author) · \(hit.sourceName)")
                                            .font(.caption).foregroundColor(.secondary)
                                        if !hit.intro.isEmpty {
                                            Text(hit.intro).font(.caption2).foregroundColor(.secondary).lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                    if hit.sourceId == ShidianGujiService.sourceId {
                                        Text("网页阅读").font(.caption2).foregroundColor(.accentColor)
                                        Image(systemName: "safari")
                                    } else if addingId == hit.id { ProgressView() }
                                    else { Image(systemName: "plus.circle") }
                                }
                            }
                        }
                    }
                }
                Section(header: Text("本地导入与书源")) {
                    Button { showFileImport = true } label: { Label("导入 TXT / EPUB 文件", systemImage: "doc.badge.plus") }
                    Button { showSourceImport = true } label: { Label("导入 Legado 书源 JSON", systemImage: "square.and.arrow.down") }
                }
                Section {
                    Text(message).font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("添加书籍")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { dismiss() } } }
            .fileImporter(isPresented: $showFileImport, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    LocalImporter.importFile(url: url) { payload, msg in
                        guard let p = payload else { message = msg; return }
                        let b = store.addBook(p.book, chapters: p.chapters)
                        store.ensureParagraphs(p.paragraphs)
                        message = "《\(b.title)》导入成功：\(p.chapters.count) 章 / \(p.paragraphs.count) 段（\(b.author)）"
                    }
                case .failure: message = "文件选择失败"
                }
            }
            .fileImporter(isPresented: $showSourceImport, allowedContentTypes: [.json, .text, .item], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first, let data = try? Data(contentsOf: url) else { return }
                    let (list, count) = BookSourceManager.shared.importSources(data: data, into: store.sources)
                    store.replaceSources(list)
                    message = "已导入 \(count) 个合规声明式书源（含脚本的高风险源已自动过滤）"
                case .failure: message = "书源文件选择失败"
                }
            }
        }
    }

    private func search() {
        let key = keyword.trimmed
        guard key.nonEmpty else { return }
        searching = true
        NetworkBookService.shared.search(keyword: key, sources: store.sources) { items, msg in
            hits = items; message = msg; searching = false
        }
    }

    private func add(_ hit: SearchHit) {
        // 识典古籍为官方网页通道：尊重站点 robots 与整理成果版权，只跳转不抓取正文
        if hit.sourceId == ShidianGujiService.sourceId {
            if let url = URL(string: hit.bookUrl), UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
                message = "已在浏览器打开识典古籍官方页面：《\(hit.title)》"
            } else {
                message = "无法打开识典古籍网页，请检查网络"
            }
            return
        }
        addingId = hit.id
        NetworkBookService.shared.fetchBook(hit: hit, sources: store.sources) { book, chapters in
            let b = store.addBook(book, chapters: chapters)
            addingId = nil
            message = "《\(b.title)》已加入书架，共 \(chapters.count) 章，可前往书架阅读（目录与正文按需联网抓取）"
        }
    }
}
