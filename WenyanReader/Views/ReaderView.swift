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
    @State private var targetParagraph = -1
    @State private var message = ""
    @State private var lastSeenParagraph = -1
    @State private var pendingAutoPlay = false
    @State private var lastScrolledSpeech = -1
    @State private var preloadProgress = ""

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
                                       highlighted: player.isPlaying && player.currentParagraphIndex == p.index,
                                       onVisible: { _ in recordProgress(p.index) })
                        .id(p.id)
                    }
                    if !message.isEmpty { Text(message).font(.caption).foregroundColor(.secondary) }
                    if player.isPlaying {
                        Text("正在朗读 · \(player.status)").font(.caption).foregroundColor(.accentColor)
                    }
                    Color.clear.frame(height: 90)
                }
                .padding()
            }
            .background(Color(hex: theme.background).ignoresSafeArea())
            .onAppear {
                load(proxy: proxy)
                installSpeechContext()
                // 按书名预取该书的句子级权威译文，加载完成后自动刷新本章译文
                ParallelCorpusService.shared.prefetch(bookTitle: book.title)
            }
            .onReceive(NotificationCenter.default.publisher(for: .wenyanCorpusReady)) { _ in
                retryTranslations()
            }
            .onReceive(NotificationCenter.default.publisher(for: .wenyanSpeechChapterEnd)) { _ in
                let cs = chapters
                if chapterIndex + 1 < cs.count {
                    pendingAutoPlay = true
                    chapterIndex += 1
                } else {
                    message = "全书已朗读完毕"
                }
            }
            .onReceive(player.$currentParagraphIndex) { idx in
                guard player.isPlaying, settings.followReadingHighlight,
                      idx >= 0, idx < paragraphs.count, idx != lastScrolledSpeech else { return }
                lastScrolledSpeech = idx
                store.recordListen(bookId: book.id, bookTitle: currentBook.title,
                                   chapter: chapterIndex, paragraph: idx)
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(paragraphs[idx].id, anchor: .center)
                }
            }
            .onChange(of: chapterIndex) { _ in
                store.setProgress(bookId: book.id, chapter: chapterIndex, paragraph: 0)
                installSpeechContext()
                load(proxy: nil)
            }
            .onChange(of: currentBook.translationEnabled) { enabled in
                if enabled { loadTranslations() }
            }
        }
        // 播放中显示悬浮控制条：当前段、所用声音、暂停/停止
        .safeAreaInset(edge: .bottom) {
            if player.isPlaying {
                SpeechFloatingBar()
            }
        }
        .navigationTitle(currentBook.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { showCatalog = true } label: { Image(systemName: "list.bullet") }
                // 点击即自动开始连续朗读，不再需要先打开面板再点一次
                Button { startListening() } label: {
                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "play.circle")
                }
                Menu {
                    Button(currentBook.translationEnabled ? "关闭逐段译文" : "开启逐段译文") {
                        store.setTranslation(book.id, enabled: !currentBook.translationEnabled)
                        if currentBook.translationEnabled { loadTranslations() }
                    }
                    Button("朗读设置与播放控制") { showSpeech = true }
                    Button("字体与主题") { showAppearance = true }
                    Button("全文检索（本地）") { showSearch = true }
                    Button(settings.verticalReading ? "切换横排阅读" : "切换竖排阅读") {
                        settings.verticalReading.toggle(); settings.save()
                    }
                    Button("重试本章译文") { retryTranslations() }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showCatalog) { catalogSheet }
        .sheet(isPresented: $showSpeech) { SpeechPanel(book: book, paragraphs: paragraphs, translations: translations,
                                                       chapterTitle: chapterTitle, chapterIndex: chapterIndex) }
        .sheet(isPresented: $showAppearance) { AppearancePanel() }
        .sheet(isPresented: $showSearch) {
            SearchPanel(book: book) { chapter, paragraph in
                targetParagraph = paragraph
                chapterIndex = chapter
                showSearch = false
            }
        }
    }

    // MARK: 数据加载

    /// 段落进入可视区即记录阅读进度（朗读断点续播、重新打开时定位都依赖它）
    private func recordProgress(_ paragraphIndex: Int) {
        guard paragraphIndex != lastSeenParagraph, paragraphIndex >= 0 else { return }
        lastSeenParagraph = paragraphIndex
        store.setProgress(bookId: book.id, chapter: chapterIndex, paragraph: paragraphIndex)
    }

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
        if pendingAutoPlay && !paragraphs.isEmpty {
            pendingAutoPlay = false
            startListening(from: 0, auto: true)
            return
        }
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

    // MARK: 朗读（点击即自动连续播放，跨章连播、断点续播、听书历史）

    private func installSpeechContext() {
        player.contextTitle = "\(currentBook.title) · \(chapterTitle)"
    }

    private func startListening(from: Int? = nil, auto: Bool = false) {
        guard !paragraphs.isEmpty else { message = "本章暂无正文可朗读"; return }
        let history = store.listenHistory().first { $0.bookId == book.id }
        let start: Int
        if let explicit = from {
            start = max(0, min(paragraphs.count - 1, explicit))
        } else if let h = history, h.chapterIdx == chapterIndex {
            start = max(0, min(paragraphs.count - 1, h.pIdx))
        } else {
            start = max(0, min(paragraphs.count - 1,
                               currentBook.lastChapter == chapterIndex ? currentBook.lastParagraph : 0))
        }
        let items = buildSpeechItems(paragraphs: Array(paragraphs.suffix(from: start)),
                                     translations: translations, chapterTitle: chapterTitle,
                                     mode: settings.mode, display: { settings.display($0) },
                                     baseIndex: start)
        guard !items.isEmpty else { message = "本章暂无正文可朗读"; return }
        installSpeechContext()
        lastScrolledSpeech = -1
        player.play(items: items, rate: settings.speechRate)
        store.recordListen(bookId: book.id, bookTitle: currentBook.title, chapter: chapterIndex, paragraph: start)
        message = auto ? "已自动连播下一章"
                  : (start > 0 ? "已从第 \(start + 1) 段（上次听书位置）开始连续朗读"
                               : "已自动开始连续朗读本章（\(items.count) 段）")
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

/// 构造连续朗读片段（阅读器与朗读面板共用）
private func buildSpeechItems(paragraphs: [Paragraph], translations: [String: String],
                             chapterTitle: String, mode: SpeechMode,
                             display: (String) -> String, baseIndex: Int = 0) -> [SpeechItem] {
    var items: [SpeechItem] = []
    for (i, p) in paragraphs.enumerated() {
        let e = GuwenPreprocessor.emotion(text: p.text,
            context: i > 0 ? paragraphs[i - 1].text : "")
        let t = display(translations[p.id] ?? LocalFallbackTranslation.translate(p.text))
        let o = display(p.text)
        let pIdx = baseIndex + i
        switch mode {
        case .original:
            items.append(SpeechItem(text: o, emotion: e, label: "\(chapterTitle) · \(pIdx + 1)", paragraphIndex: pIdx))
        case .translated:
            items.append(SpeechItem(text: t, emotion: e, label: "\(chapterTitle) · 译文 \(pIdx + 1)", paragraphIndex: pIdx))
        case .both:
            items.append(SpeechItem(text: o, emotion: e, label: "\(chapterTitle) · 原文 \(pIdx + 1)", paragraphIndex: pIdx))
            items.append(SpeechItem(text: t, emotion: e, label: "\(chapterTitle) · 译文 \(pIdx + 1)", paragraphIndex: pIdx))
        }
    }
    return items
}

// MARK: - 段落块（逐段译文常驻；已取消逐段朗读与书签/笔记）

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
    var highlighted: Bool = false
    var onVisible: (Int) -> Void = { _ in }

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
                    .stroke(Color(hex: "A8342A").opacity(frame || highlighted ? 0.45 : 0),
                            lineWidth: highlighted ? 2 : 1)
            )
            .background(highlighted ? Color.accentColor.opacity(0.09) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Text("· \(p.index + 1)").font(.caption2).foregroundColor(Color(hex: theme.secondary))
            if translated {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Rectangle().fill(Color.accentColor).frame(width: 3, height: 12)
                        Text(online ? "现代汉语译文 · 在线精译" : "现代汉语译文 · 本机初译")
                            .font(.caption).foregroundColor(.accentColor)
                        Spacer()
                        Text(online ? "已缓存" : "在线精译稍后自动升级").font(.caption2).foregroundColor(.secondary)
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
        .onAppear { onVisible(p.index) }
    }
}

/// 悬浮播放条：朗读中常驻底部，显示当前段与所用声音，可暂停 / 继续 / 停止
private struct SpeechFloatingBar: View {
    @EnvironmentObject var player: SpeechPlayer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentLabel)
                    .font(.caption).lineLimit(1)
                Text("\(player.engineName) · \(player.status)")
                    .font(.caption2).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.circle.fill").font(.title2)
            }
            Button {
                if player.isPlaying { player.pause() } else { player.resume() }
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2)
            }
            Button { player.next() } label: {
                Image(systemName: "forward.circle.fill").font(.title2)
            }
            Button {
                player.stop()
            } label: {
                Image(systemName: "stop.circle.fill")
                    .font(.title2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 10)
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

// MARK: - 全文检索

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

// MARK: - 朗读设置与外观面板

private struct SpeechPanel: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var player: SpeechPlayer
    @EnvironmentObject var store: LibraryStore
    let book: Book
    let paragraphs: [Paragraph]
    let translations: [String: String]
    let chapterTitle: String
    let chapterIndex: Int
    @Environment(\.dismiss) var dismiss
    @State private var note = ""
    @State private var preloading = false
    @State private var preloadProgress = ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("朗读模式")) {
                    Picker("模式", selection: $settings.speechMode) {
                        ForEach(SpeechMode.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }.pickerStyle(.segmented)
                    HStack { Text("语速"); Slider(value: $settings.speechRate, in: 0.5...2.0, step: 0.05); Text(String(format: "%.2fx", settings.speechRate)).font(.caption) }
                    HStack { Text("音调"); Slider(value: $settings.speechPitch, in: 0.8...1.2, step: 0.02); Text(String(format: "%.2f", settings.speechPitch)).font(.caption) }
                }
                Section(header: Text("播放控制")) {
                    Button("从上次听书位置连续播放") {
                        let history = store.listenHistory().first { $0.bookId == book.id }
                        let start = (history?.chapterIdx == chapterIndex) ? (history?.pIdx ?? 0)
                            : (book.lastChapter == chapterIndex ? book.lastParagraph : 0)
                        let items = buildSpeechItems(paragraphs: Array(paragraphs.suffix(from: start)),
                                                     translations: translations,
                                                     chapterTitle: chapterTitle, mode: settings.mode,
                                                     display: settings.display, baseIndex: start)
                        guard !items.isEmpty else { note = "本章暂无正文"; return }
                        player.contextTitle = "\(book.title) · \(chapterTitle)"
                        player.play(items: items, rate: settings.speechRate)
                        store.recordListen(bookId: book.id, bookTitle: book.title, chapter: chapterIndex, paragraph: start)
                        note = start > 0 ? "已从第 \(start + 1) 段开始播放" : "已从头开始播放"
                    }
                    Button("从头播放本章") { playAll() }
                    HStack {
                        Button("上一段") { player.previous() }
                        Spacer()
                        Button("播放/继续") { if player.isPlaying { player.pause() } else { player.resume() } }
                        Spacer()
                        Button("下一段") { player.next() }
                        Spacer()
                        Button("停止") { player.stop() }
                    }.buttonStyle(.borderless)
                    Text(player.status).font(.caption).foregroundColor(.secondary)
                }
                Section(header: Text("睡眠定时（借鉴 candela / moyin-reader）")) {
                    Picker("自动停止", selection: $settings.sleepTimerMinutes) {
                        Text("关闭").tag(0)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("45 分钟").tag(45)
                        Text("60 分钟").tag(60)
                        Text("读完本章停").tag(-1)
                    }
                    .onChange(of: settings.sleepTimerMinutes) { player.setSleepTimer(minutes: $0) }
                    Toggle("跨章自动连播", isOn: $settings.autoPlayNextChapter)
                    Toggle("边听边读（自动滚动并高亮当前段）", isOn: $settings.followReadingHighlight)
                }
                Section(header: Text("离线听书（音频缓存）"),
                         footer: Text("已合成的段落按「音色+语速」缓存在本机，重听零流量；预下载后断网也能用所选音色听完整章。缓存上限 120MB，可在设置页清理。")) {
                    Button {
                        preloadChapter()
                    } label: {
                        HStack {
                            Label(preloading ? "正在预下载…" : "预下载本章听书音频", systemImage: "arrow.down.circle")
                            Spacer()
                            if !preloadProgress.isEmpty { Text(preloadProgress).font(.caption).foregroundColor(.secondary) }
                        }
                    }.disabled(preloading || paragraphs.isEmpty)
                    HStack {
                        Text("已缓存音频"); Spacer()
                        Text(String(format: "%.1f MB", Double(SpeechAudioCache.shared.sizeBytes()) / 1048576))
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                Section(footer: Text("支持锁屏 / 控制中心播放控制与耳机线控；来电、拔耳机自动暂停。在线失败自动回退 iOS 系统语音。")) {
                    if !note.isEmpty { Text(note).font(.caption) }
                }
            }
            .navigationTitle("听书 · \(chapterTitle)")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { settings.save(); dismiss() } } }
        }
    }

    private func preloadChapter() {
        preloading = true
        preloadProgress = "0/\(paragraphs.count)"
        let items = buildSpeechItems(paragraphs: paragraphs, translations: translations,
                                     chapterTitle: chapterTitle, mode: settings.mode,
                                     display: settings.display)
        let group = DispatchGroup()
        let lock = NSLock()
        let sem = DispatchSemaphore(value: 3)   // 最多 3 路并发，避免触发在线 TTS 限流
        var done = 0
        var ok = 0
        for item in items {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                sem.wait()
                TTSService.shared.prefetch(text: item.text, emotion: item.emotion, rate: settings.speechRate) { success in
                    sem.signal()
                    lock.lock(); done += 1; if success { ok += 1 }
                    let cur = done; lock.unlock()
                    DispatchQueue.main.async { preloadProgress = "\(cur)/\(items.count)" }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            preloading = false
            note = "已缓存 \(ok)/\(items.count) 段，可离线收听"
            preloadProgress = ""
        }
    }

    private func playAll() {
        let items = buildSpeechItems(paragraphs: paragraphs, translations: translations,
                                     chapterTitle: chapterTitle, mode: settings.mode,
                                     display: settings.display)
        guard !items.isEmpty else { note = "本章暂无正文"; return }
        player.contextTitle = "\(book.title) · \(chapterTitle)"
        player.play(items: items, rate: settings.speechRate)
        store.recordListen(bookId: book.id, bookTitle: book.title, chapter: chapterIndex, paragraph: 0)
        note = "已加入 \(items.count) 个朗读片段，支持后台播放与跨章连播"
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
