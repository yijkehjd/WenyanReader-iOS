import SwiftUI

struct ReaderView: View {
    let book: Book
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var player: SpeechPlayer
    @State private var chapterIndex: Int
    @State private var paragraphs: [Paragraph] = []
    @State private var translations: [String: String] = [:]
    @State private var loading = false
    @State private var showCatalog = false
    @State private var showSpeech = false
    @State private var showAppearance = false
    @State private var message = ""

    init(book: Book) {
        self.book = book
        _chapterIndex = State(initialValue: book.lastChapter)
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
                LazyVStack(alignment: .leading, spacing: 22) {
                    Text(chapterTitle).font(.title2).bold().foregroundColor(Color(hex: theme.foreground))
                        .padding(.bottom, 4)
                    if loading { HStack { ProgressView(); Text("正在获取正文…").font(.caption) } }
                    ForEach(paragraphs) { p in
                        ParagraphBlock(p: p, translated: currentBook.translationEnabled,
                                       text: translations[p.id], theme: theme, fontSize: settings.fontSize) {
                            playParagraph(p)
                        }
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
                    Button("重试本章译文") { retryTranslations() }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showCatalog) { catalogSheet }
        .sheet(isPresented: $showSpeech) { SpeechPanel(book: book, paragraphs: paragraphs, translations: translations,
                                                       chapterTitle: chapterTitle) }
        .sheet(isPresented: $showAppearance) { AppearancePanel() }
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
        if store.hasParagraphs(book.id, chapter: chapterIndex) {
            paragraphs = store.paragraphs(book.id, chapter: chapterIndex)
            afterParagraphs(proxy: proxy)
        } else {
            loading = true
            NetworkBookService.shared.content(book: book, chapter: ch, sources: store.sources) { [weak self] ps in
                guard let self = self else { return }
                self.store.ensureParagraphs(ps)
                DispatchQueue.main.async {
                    self.paragraphs = ps
                    self.loading = false
                    self.afterParagraphs(proxy: proxy)
                }
            }
        }
    }

    private func afterParagraphs(proxy: ScrollViewProxy?) {
        if currentBook.translationEnabled { loadTranslations() }
        if let p = proxy, currentBook.lastChapter == chapterIndex, currentBook.lastParagraph < paragraphs.count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                p.scrollTo(paragraphs[currentBook.lastParagraph].id, anchor: .top)
            }
        }
    }

    private func loadTranslations() {
        guard currentBook.translationEnabled else { return }
        for (i, p) in paragraphs.enumerated() {
            if let c = store.cachedTranslation(p.id) { translations[p.id] = c.text; continue }
            if translations[p.id] != nil { continue }
            translations[p.id] = nil
            let before = i > 0 ? paragraphs[i - 1].text : ""
            let after = i + 1 < paragraphs.count ? paragraphs[i + 1].text : ""
            let context = (before + " " + after).trimmed
            TranslationService.shared.translate(paragraph: p, context: context) { text, _ in
                translations[p.id] = text
            }
        }
    }

    private func retryTranslations() {
        for p in paragraphs { store.clearTranslation(p.id); translations[p.id] = nil }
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
        let translated = translations[p.id] ?? LocalFallbackTranslation.translate(p.text)
        switch mode {
        case .original:
            return [SpeechItem(text: p.text, emotion: emotion, label: "\(chapterTitle) · 原文")]
        case .translated:
            return [SpeechItem(text: translated, emotion: emotion, label: "\(chapterTitle) · 译文")]
        case .both:
            return [SpeechItem(text: p.text, emotion: emotion, label: "\(chapterTitle) · 原文"),
                    SpeechItem(text: translated, emotion: emotion, label: "\(chapterTitle) · 译文")]
        }
    }

    private var catalogSheet: some View {
        NavigationView {
            List(chapters) { c in
                Button {
                    chapterIndex = c.index
                    showCatalog = false
                } label: {
                    HStack {
                        Text(c.title).foregroundColor(c.index == chapterIndex ? .accentColor : .primary)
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

private struct ParagraphBlock: View {
    let p: Paragraph
    let translated: Bool
    let text: String?
    let theme: ReadingTheme
    let fontSize: Double
    let onSpeak: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(p.text)
                .font(.system(size: fontSize, weight: .regular, design: .serif))
                .lineSpacing(fontSize * 0.45)
                .foregroundColor(Color(hex: theme.foreground))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button { onSpeak() } label: { Label("朗读本段", systemImage: "play.fill").font(.caption2) }
                    .buttonStyle(.borderless)
                Text("· \(p.index + 1)").font(.caption2).foregroundColor(Color(hex: theme.secondary))
            }
            if translated {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Rectangle().fill(Color.accentColor).frame(width: 3, height: 12)
                        Text("现代汉语译文").font(.caption).foregroundColor(.accentColor)
                    }
                    Text(text ?? "正在翻译…（首次翻译后写入本地缓存，可离线阅读）")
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
            let t = translations[p.id] ?? LocalFallbackTranslation.translate(p.text)
            switch mode {
            case .original: items.append(SpeechItem(text: p.text, emotion: e, label: "\(chapterTitle) · \(i + 1)"))
            case .translated: items.append(SpeechItem(text: t, emotion: e, label: "\(chapterTitle) · 译文 \(i + 1)"))
            case .both:
                items.append(SpeechItem(text: p.text, emotion: e, label: "\(chapterTitle) · 原文 \(i + 1)"))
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
            }
            .navigationTitle("阅读外观")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("保存") { settings.save(); dismiss() } } }
        }
    }
}
