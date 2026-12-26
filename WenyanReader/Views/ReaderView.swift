import SwiftUI

struct ReaderView: View {
    let book: Book
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var player: SpeechPlayer
    @State private var chapterIndex: Int
    @State private var paragraphs: [Paragraph] = []
    @State private var translations: [String: String] = [:]
    @State private var translationOnline: [String: Bool] = [:]
    @State private var loading = false
    @State private var showCatalog = false
    @State private var showSpeech = false
    @State private var showAppearance = false
    @State private var showSearch = false
    @State private var showMarks = false
    @State private var markTarget: Paragraph?
    @State private var targetParagraph = -1
    @State private var message = ""

    init(book: Book, startChapter: Int = -1) {
        self.book = book
        _chapterIndex = State(initialValue: startChapter >= 0 ? startChapter : book.lastChapter)
    }

    private var currentBook: Book { store.books.first { $0.id == book.id } ?? book }
    private var chapters: [Chapter] { store.chapters(book.id) }
    private var theme: ReadingTheme { settings.readingTheme }
    private var chapterTitle: String {
        let c = chapters
        return chapterIndex < c.count ? c[chapterIndex].title : "正文"
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: settings.verticalReading ? 14 : 22) {
                    Text(settings.display(chapterTitle)).font(.title2).bold()
                        .foregroundColor(Color(hex: theme.foreground))
                        .padding(.bottom, 4)
                    if loading { HStack { ProgressView(); Text("正在获取正文…").font(.caption) } }
                    ForEach(paragraphs) { p in
                        ParagraphBlock(p: p, text: settings.display(p.text),
                                       translated: currentBook.translationEnabled,
                                       translation: translations[p.id].map { settings.display($0) },
                                       online: translationOnline[p.id] ?? false,
                                       theme: theme, fontSize: settings.fontSize,
                                       vertical: settings.verticalReading,
                                       frame: settings.showFrame,
                                       onSpeak: { playParagraph(p) },
                                       onMark: { markTarget = p })
                        .id(p.id)
                    }
                    if !message.isEmpty { Text(message).font(.caption).foregroundColor(.secondary) }
                    Color.clear.frame(height: 90)
                }
                .padding()
            }
            .background(Color(hex: theme.background).ignoresSafeArea())
            .onAppear { load(proxy: proxy) }
            .onChange(of: chapterIndex) { _ in
                store.setProgress(bookId: book.id, chapter: chapterIndex, paragraph: 0)
                load(proxy: nil)
            }
            .onChange(of: currentBook.translationEnabled) { enabled in
                if enabled { loadTranslations() }
            }
        }
        .navigationTitle(currentBook.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { showCatalog = true } label: { Image(systemName: "list.bullet") }
                Button { showSpeech = true } label: { Image(systemName: "play.circle") }
                Menu {
                    Button(currentBook.translationEnabled ? "关闭逐段译文" : "开启逐段译文") {
                        store.setTranslation(book.id, enabled: !currentBook.translationEnabled)
                        if currentBook.translationEnabled { loadTranslations() }
                    }
                    Button("字体与主题") { showAppearance = true }
                    Button("全文检索（本地）") { showSearch = true }
                    Button("书签与笔记") { showMarks = true }
                    Button(settings.verticalReading ? "切换横排阅读" : "切换竖排阅读") {
                        settings.verticalReading.toggle(); settings.save()
                    }
                    Button("重试本章译文") { retryTranslations() }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showCatalog) { catalogSheet }
        .sheet(isPresented: $showSpeech) { SpeechPanel(book: book, paragraphs: paragraphs, translations: translations,
                                                       chapterTitle: chapterTitle) }
        .sheet(isPresented: $showAppearance) { AppearancePanel() }
        .sheet(isPresented: $showSearch) {
            SearchPanel(book: book) { chapter, paragraph in
                targetParagraph = paragraph
                chapterIndex = chapter
                showSearch = false
            }
        }
        .sheet(isPresented: $showMarks) {
            MarksPanel(book: book) { chapter, paragraph in
                targetParagraph = paragraph
                chapterIndex = chapter
                showMarks = false
            }
        }
        .sheet(item: $markTarget) { p in
            NoteEditor(p: p, book: currentBook, chapterTitle: chapterTitle)
        }
    }

    // MARK: 数据加载

    private func load(proxy: ScrollViewProxy?) {
        let cs = chapters
        guard chapterIndex < cs.count else {
            message = "暂无章节内容，请返回书架重新添加或刷新书源。"
            return
        }
        let ch = cs[chapterIndex]
        translations = [:]
        translationOnline = [:]
        if store.hasParagraphs(book.id, chapter: chapterIndex) {
            paragraphs = store.paragraphs(book.id, chapter: chapterIndex)
            afterParagraphs(proxy: proxy)
        } else {
            loading = true
            NetworkBookService.shared.content(book: book, chapter: ch, sources: store.sources) { ps in
                store.ensureParagraphs(ps)
                DispatchQueue.main.async {
                    paragraphs = ps
                    loading = false
                    afterParagraphs(proxy: proxy)
                }
            }
        }
    }

    private func afterParagraphs(proxy: ScrollViewProxy?) {
        if currentBook.translationEnabled { loadTranslations() }
        let target = targetParagraph >= 0 ? targetParagraph
            : (currentBook.lastChapter == chapterIndex ? currentBook.lastParagraph : -1)
        if target >= 0 && target < paragraphs.count {
            targetParagraph = -1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                proxy?.scrollTo(paragraphs[target].id, anchor: .top)
            }
        }
    }

    private func loadTranslations() {
        guard currentBook.translationEnabled else { return }
        for (i, p) in paragraphs.enumerated() {
            if let c = store.cachedTranslation(p.id) {
                translations[p.id] = c.text
                translationOnline[p.id] = !c.engine.hasPrefix("local")
                continue
            }
            if translations[p.id] != nil { continue }
            let before = i > 0 ? paragraphs[i - 1].text : ""
            let after = i + 1 < paragraphs.count ? paragraphs[i + 1].text : ""
            let context = (before + " " + after).trimmed
            TranslationService.shared.translate(paragraph: p, context: context) { text, online in
                translations[p.id] = text
                translationOnline[p.id] = online
            }
        }
    }

    private func retryTranslations() {
        for p in paragraphs {
            store.clearTranslation(p.id)
            TranslationService.shared.forget(p.id)
            translations[p.id] = nil
            translationOnline[p.id] = false
        }
        loadTranslations()
    }

    // MARK: 朗读

    private func playParagraph(_ p: Paragraph) {
        let emotion = GuwenPreprocessor.emotion(text: p.text, context: "")
        let items = itemsFor(paragraph: p, emotion: emotion)
        player.play(items: items, rate: settings.speechRate)
    }

    private func itemsFor(paragraph p: Paragraph, emotion: Emotion) -> [SpeechItem] {
        let mode = settings.mode
        let translated = settings.display(translations[p.id] ?? LocalFallbackTranslation.translate(p.text))
        let original = settings.display(p.text)
        switch mode {
        case .original:
            return [SpeechItem(text: original, emotion: emotion, label: "\(chapterTitle) · 原文")]
        case .translated:
            return [SpeechItem(text: translated, emotion: emotion, label: "\(chapterTitle) · 译文")]
        case .both:
            return [SpeechItem(text: original, emotion: emotion, label: "\(chapterTitle) · 原文"),
                    SpeechItem(text: translated, emotion: emotion, label: "\(chapterTitle) · 译文")]
        }
    }

    private var catalogSheet: some View {
        NavigationView {
            List(chapters) { c in
                Button {
                    targetParagraph = -1
                    chapterIndex = c.index
                    showCatalog = false
                } label: {
                    HStack {
                        Text(settings.display(c.title)).foregroundColor(c.index == chapterIndex ? .accentColor : .primary)
                        Spacer()
                        if c.index == chapterIndex { Image(systemName: "checkmark") }
                    }
                }
            }
            .navigationTitle("目录 · \(chapters.count) 章")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { showCatalog = false } } }
        }
    }
}

// MARK: - 段落块（支持竖排、简繁、版框、书签）

private struct ParagraphBlock: View {
    let p: Paragraph
    let text: String
    let translated: Bool
    let translation: String?
    let online: Bool
    let theme: ReadingTheme
    let fontSize: Double
    let vertical: Bool
    let frame: Bool
    let onSpeak: () -> Void
    let onMark: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if vertical {
                    VerticalText(text: text, fontSize: fontSize, color: Color(hex: theme.foreground))
                } else {
                    Text(text)
                        .font(.system(size: fontSize, weight: .regular, design: .serif))
                        .lineSpacing(fontSize * 0.45)
                        .foregroundColor(Color(hex: theme.foreground))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(frame ? 10 : 0)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color(hex: "A8342A").opacity(frame ? 0.45 : 0), lineWidth: 1)
            )
            HStack(spacing: 12) {
                Button { onSpeak() } label: { Label("朗读本段", systemImage: "play.fill").font(.caption2) }
                    .buttonStyle(.borderless)
                Button { onMark() } label: { Label("书签/笔记", systemImage: "bookmark").font(.caption2) }
                    .buttonStyle(.borderless)
                Text("· \(p.index + 1)").font(.caption2).foregroundColor(Color(hex: theme.secondary))
            }
            if translated {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Rectangle().fill(Color.accentColor).frame(width: 3, height: 12)
                        Text(online ? "现代汉语译文 · 在线精译" : "现代汉语译文 · 本机即时")
                            .font(.caption).foregroundColor(.accentColor)
                        Spacer()
                        Text(online ? "已缓存" : "离线可用").font(.caption2).foregroundColor(.secondary)
                    }
                    Text(translation ?? "正在准备本机译文…")
                        .font(.system(size: fontSize - 2))
                        .lineSpacing((fontSize - 2) * 0.4)
                        .foregroundColor(Color(hex: theme.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

/// 右起竖排：按列切分字符，横向滚动阅读（借鉴子衿古籍竖排体验）
private struct VerticalText: View {
    let text: String
    let fontSize: Double
    let color: Color
    private let columnHeight: CGFloat = 330

    private struct VColumn: Identifiable {
        let id: Int
        let chars: [String]
    }

    var body: some View {
        let step = fontSize * 1.30
        let perColumn = max(4, Int(columnHeight / step))
        let chars = Array(text).map { String($0) }
        var cols: [VColumn] = []
        var i = 0
        while i < chars.count {
            let end = min(i + perColumn, chars.count)
            cols.append(VColumn(id: cols.count, chars: Array(chars[i..<end])))
            i = end
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: fontSize * 0.30) {
                ForEach(Array(cols.reversed())) { col in
                    VStack(alignment: .center, spacing: fontSize * 0.16) {
                        ForEach(col.chars.indices, id: \.self) { j in
                            Text(col.chars[j]).font(.system(size: fontSize, design: .serif))
                                .foregroundColor(color)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: fontSize * 1.05, height: columnHeight, alignment: .top)
                }
            }.padding(.horizontal, 2)
        }
        .frame(height: columnHeight)
    }
}

// MARK: - 书签 / 笔记 / 全文检索

private struct NoteEditor: View {
    let p: Paragraph
    let book: Book
    let chapterTitle: String
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    @State private var note = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("摘录 · \(chapterTitle) 第\(p.index + 1)段")) {
                    Text(p.text).font(.callout).foregroundColor(.secondary)
                }
                Section(header: Text("读书笔记（可留空，仅存本机）")) {
                    TextEditor(text: $note).frame(height: 130)
                }
                Section {
                    Button("保存书签与笔记") {
                        let m = Mark(id: "m_" + (p.id + String(Date().timeIntervalSince1970)).sha1,
                                     bookId: book.id, bookTitle: book.title,
                                     chapterIdx: p.chapterIndex, pIdx: p.index,
                                     excerpt: String(p.text.prefix(160)), note: note.trimmed)
                        store.addMark(m)
                        dismiss()
                    }
                }
            }
            .navigationTitle("书签与笔记")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { dismiss() } } }
        }
    }
}

private struct SearchPanel: View {
    let book: Book
    let onJump: (Int, Int) -> Void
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
                        TextField("输入要检索的字句", text: $keyword)
                        Button("检索") { results = store.searchParagraphs(keyword.trimmed, bookId: book.id) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                if !keyword.trimmed.isEmpty && results.isEmpty {
                    Text("本地已缓存的正文中没有匹配（可先翻读章节后再检索）")
                        .font(.caption).foregroundColor(.secondary)
                }
                ForEach(results) { r in
                    Button {
                        onJump(r.chapterIdx, r.pIdx)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("第\(r.chapterIdx + 1)章 · \(r.chapterTitle)")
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
}

private struct MarksPanel: View {
    let book: Book
    let onJump: (Int, Int) -> Void
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss

    private var marks: [Mark] { store.marks.filter { $0.bookId == book.id } }

    var body: some View {
        NavigationView {
            List {
                if marks.isEmpty { Text("本书还没有书签或笔记").font(.caption).foregroundColor(.secondary) }
                ForEach(marks) { m in
                    VStack(alignment: .leading, spacing: 6) {
                        Button { onJump(m.chapterIdx, m.pIdx) } label: {
                            Text("第\(m.chapterIdx + 1)章 · 第\(m.pIdx + 1)段").font(.caption).foregroundColor(.accentColor)
                        }.buttonStyle(.borderless)
                        Text(m.excerpt).font(.callout).lineLimit(3)
                        if !m.note.isEmpty { Text("笔记：\(m.note)").font(.caption).foregroundColor(.secondary) }
                    }
                    .swipeActions {
                        Button(role: .destructive) { store.deleteMark(m.id) } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }
            .navigationTitle("书签与笔记 · \(marks.count)")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { dismiss() } } }
        }
    }
}

// MARK: - 朗读与外观面板

private struct SpeechPanel: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var player: SpeechPlayer
    let book: Book
    let paragraphs: [Paragraph]
    let translations: [String: String]
    let chapterTitle: String
    @Environment(\.dismiss) var dismiss
    @State private var note = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("朗读模式")) {
                    Picker("模式", selection: $settings.speechMode) {
                        ForEach(SpeechMode.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }.pickerStyle(.segmented)
                    HStack { Text("语速"); Slider(value: $settings.speechRate, in: 0.5...2.0, step: 0.05); Text(String(format: "%.2fx", settings.speechRate)).font(.caption) }
                }
                Section(header: Text("播放控制")) {
                    Button("连续听书（从本章开头）") { playAll() }
                    HStack {
                        Button("播放/继续") { if player.isPlaying { player.pause() } else { player.resume() } }
                        Spacer()
                        Button("暂停") { player.pause() }
                        Spacer()
                        Button("下一段") { player.next() }
                        Spacer()
                        Button("停止") { player.stop() }
                    }.buttonStyle(.borderless)
                    Text(player.status).font(.caption).foregroundColor(.secondary)
                }
                Section(footer: Text("默认使用免 Key 的 Edge 神经语音（SSML 控制情感、停顿、重音与语调），失败自动回退系统语音；可在设置页切换第一梯队情感 TTS。")) {
                    if !note.isEmpty { Text(note).font(.caption) }
                }
            }
            .navigationTitle("听书 · \(chapterTitle)")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { settings.save(); dismiss() } } }
        }
    }

    private func playAll() {
        let mode = settings.mode
        var items: [SpeechItem] = []
        for (i, p) in paragraphs.enumerated() {
            let e = GuwenPreprocessor.emotion(text: p.text,
                context: i > 0 ? paragraphs[i - 1].text : "")
            let t = settings.display(translations[p.id] ?? LocalFallbackTranslation.translate(p.text))
            let o = settings.display(p.text)
            switch mode {
            case .original: items.append(SpeechItem(text: o, emotion: e, label: "\(chapterTitle) · \(i + 1)"))
            case .translated: items.append(SpeechItem(text: t, emotion: e, label: "\(chapterTitle) · 译文 \(i + 1)"))
            case .both:
                items.append(SpeechItem(text: o, emotion: e, label: "\(chapterTitle) · 原文 \(i + 1)"))
                items.append(SpeechItem(text: t, emotion: e, label: "\(chapterTitle) · 译文 \(i + 1)"))
            }
        }
        guard !items.isEmpty else { note = "本章暂无正文"; return }
        player.play(items: items, rate: settings.speechRate)
        note = "已加入 \(items.count) 个朗读片段，支持后台播放"
    }
}

private struct AppearancePanel: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("字体")) {
                    HStack { Text("字号"); Slider(value: $settings.fontSize, in: 14...30, step: 1); Text("\(Int(settings.fontSize))").font(.caption) }
                    Text("示例：子曰，学而时习之，不亦说乎？").font(.system(size: settings.fontSize, design: .serif))
                }
                Section(header: Text("背景主题")) {
                    Picker("主题", selection: $settings.theme) {
                        ForEach(ReadingTheme.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }.pickerStyle(.segmented)
                }
                Section(header: Text("版式（借鉴子衿古籍阅读器）"), footer: Text("竖排为右起竖列、横向滚动；简繁仅影响显示与朗读，不改动原文与译文缓存；版框显示朱丝界栏。")) {
                    Toggle("右起竖排阅读", isOn: $settings.verticalReading)
                    Picker("简繁显示", selection: $settings.scriptMode) {
                        Text("原貌").tag(0)
                        Text("简体").tag(1)
                        Text("繁体").tag(2)
                    }.pickerStyle(.segmented)
                    Toggle("版框界栏", isOn: $settings.showFrame)
                }
            }
            .navigationTitle("阅读外观")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("保存") { settings.save(); dismiss() } } }
        }
    }
}
