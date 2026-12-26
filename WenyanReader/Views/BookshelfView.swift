import SwiftUI

struct BookshelfView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var showAdd = false
    @State private var showSearch = false
    @State private var readerBook: Book?
    @State private var readerChapter = 0
    @State private var navigateReader = false
    // 批量管理（多选 / 全选 / 批量移出书架）
    @State private var selectionMode = false
    @State private var selected: Set<String> = []
    @State private var showDeleteConfirm = false
    @State private var showListenHistory = false

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 16)]

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if let b = readerBook {
                    NavigationLink(destination: ReaderView(book: b, startChapter: readerChapter),
                                   isActive: $navigateReader) { EmptyView() }.hidden()
                }
                if !store.status.isEmpty || store.bootstrapping {
                    HStack(spacing: 8) {
                        if store.bootstrapping { ProgressView().scaleEffect(0.8) }
                        Text(store.status).font(.caption).foregroundColor(.secondary).lineLimit(2)
                        Spacer()
                    }.padding(.horizontal).padding(.vertical, 6)
                }
                if store.books.isEmpty {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "books.vertical").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("书架还是空的").font(.headline)
                        Text("点右上角 + 输入书名直搜加书，或导入本地 TXT / EPUB").font(.caption)
                            .foregroundColor(.secondary).multilineTextAlignment(.center)
                        Button("添加第一本书") { showAdd = true }.buttonStyle(.borderedProminent)
                    }.padding()
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(store.books) { book in
                                if selectionMode {
                                    Button {
                                        if selected.contains(book.id) { selected.remove(book.id) }
                                        else { selected.insert(book.id) }
                                    } label: {
                                        ZStack(alignment: .topTrailing) {
                                            BookCell(book: book)
                                            Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundColor(selected.contains(book.id) ? .accentColor : .secondary)
                                                .background(Circle().fill(Color(uiColor: .systemBackground)).opacity(0.85))
                                                .padding(4)
                                        }
                                        .opacity(selected.contains(book.id) ? 1.0 : 0.82)
                                    }.buttonStyle(.plain)
                                } else {
                                    NavigationLink(destination: ReaderView(book: book)) {
                                        BookCell(book: book)
                                    }.buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) { store.removeBook(book.id) } label: {
                                            Label("移出书架", systemImage: "trash")
                                        }
                                        Button { selectionMode = true; selected = [book.id] } label: {
                                            Label("批量管理", systemImage: "checkmark.circle")
                                        }
                                    }
                                }
                            }
                        }.padding()
                    }
                    if selectionMode {
                        HStack(spacing: 10) {
                            Text("已选 \(selected.count) 本").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Button("全选") { selected = Set(store.books.map { $0.id }) }
                                .font(.caption).disabled(selected.count == store.books.count)
                            Button("移出书架") { showDeleteConfirm = true }
                                .buttonStyle(.borderedProminent).tint(.red)
                                .disabled(selected.isEmpty)
                        }
                        .padding(.horizontal).padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemBackground))
                    }
                }
            }
            .navigationTitle("文言阅 · 书架")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        if !selectionMode {
                            Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                            Button { showListenHistory = true } label: { Image(systemName: "headphones") }
                            Button { showAdd = true } label: { Image(systemName: "plus") }
                        }
                        Button {
                            if selectionMode { selectionMode = false; selected = [] }
                            else { selectionMode = true; selected = [] }
                        } label: { Text(selectionMode ? "完成" : "编辑").font(.subheadline) }
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Text("\(store.books.count) 本 · \(store.sources.filter { $0.enabled }.count) 源")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .alert("移出书架", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) { }
                Button("移出 \(selected.count) 本", role: .destructive) {
                    store.removeBooks(selected)
                    selected = []
                    selectionMode = false
                }
            } message: {
                Text("将连同本地缓存的目录、正文、译文与阅读进度一并移除，此操作不可撤销。")
            }
            .sheet(isPresented: $showAdd) { AddBookView() }
            .sheet(isPresented: $showSearch) { GlobalSearchView { jump($0, $1) } }
            .sheet(isPresented: $showListenHistory) { ListenHistoryView { bookId, chapter in
                jump(bookId, chapter)
            } }
        }
    }

    private func jump(_ bookId: String, _ chapter: Int) {
        guard let b = store.books.first(where: { $0.id == bookId }) else { return }
        showSearch = false
        readerBook = b
        readerChapter = chapter
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { navigateReader = true }
    }
}

private struct BookCell: View {
    let book: Book
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: [Color(hex: "8C6E54"), Color(hex: "C8A97E")],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 132)
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(.headline).foregroundColor(.white).lineLimit(2)
                    Text(book.author.isEmpty ? book.origin : book.author).font(.caption2).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                }.padding(8)
            }
            HStack(spacing: 4) {
                if book.translationEnabled { Label("译文", systemImage: "character.book.closed").font(.caption2).foregroundColor(.accentColor) }
                Spacer()
                Text("第\(book.lastChapter + 1)章").font(.caption2).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 全书架检索与书签总览（借鉴子衿古籍「天地全文检索 / 个人读书」）

private struct GlobalSearchView: View {
    let onJump: (String, Int) -> Void
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) var dismiss
    @State private var keyword = ""
    @State private var results: [SearchResult] = []

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack {
                        TextField("检索已缓存正文（如：天地、仁义）", text: $keyword)
                        Button("检索") { search() }.buttonStyle(.borderedProminent)
                    }
                }
                if !keyword.trimmed.isEmpty && results.isEmpty {
                    Text("没有匹配。全文检索覆盖已缓存的章节正文，可先翻读章节再检索。")
                        .font(.caption).foregroundColor(.secondary)
                }
                ForEach(results) { r in
                    Button { onJump(r.bookId, r.chapterIdx) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(r.bookTitle) · 第\(r.chapterIdx + 1)章 \(r.chapterTitle)")
                                .font(.caption).foregroundColor(.accentColor)
                            Text(settings.display(r.text)).font(.callout).lineLimit(3)
                        }
                    }
                }
            }
            .navigationTitle("全文检索 · \(results.count) 处")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { dismiss() } } }
        }
    }

    private func search() {
        let k = keyword.trimmed
        guard !k.isEmpty else { return }
        results = store.searchParagraphs(k)
    }
}

/// 听书历史：按最近收听排序，点击直达该章；进入阅读页点朗读即从上次听书位置续播
private struct ListenHistoryView: View {
    let onJump: (String, Int) -> Void
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationView {
            List {
                let records = store.listenHistory()
                if records.isEmpty {
                    Text("还没有听书记录。打开任意书籍点右上角朗读按钮即可开始。")
                        .font(.caption).foregroundColor(.secondary)
                }
                ForEach(records) { r in
                    Button {
                        onJump(r.bookId, r.chapterIdx)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.bookTitle).font(.headline)
                            HStack {
                                Text("第\(r.chapterIdx + 1)章 · 第\(r.pIdx + 1)段")
                                Spacer()
                                Text(Date(timeIntervalSince1970: r.lastAt), style: .relative)
                            }.font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("听书历史")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { dismiss() } } }
        }
    }
}

