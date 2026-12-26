import Foundation
import SwiftUI

/// 业务门面：UI 只与它交互，所有持久化走 Database
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()
    @Published var books: [Book] = []
    @Published var sources: [BookSource] = []
    @Published var status: String = ""
    @Published var bootstrapping: Bool = false
    @Published var marks: [Mark] = []

    private let db = Database.shared

    private init() {
        books = db.allBooks()
        sources = db.allSources()
        marks = db.allMarks()
        cleanupLegacyFictionSources()
    }

    /// 一次性迁移：按用户要求移除历史遗留的网络小说订阅源，只保留内置公版古籍通道。
    /// 用户仍可在书源页自行添加/导入合规订阅。
    private func cleanupLegacyFictionSources() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "fiction_cleanup_v2") else { return }
        let kept = sources.filter { $0.id.hasPrefix("builtin-") }
        db.saveSources(kept)
        sources = kept
        d.set(true, forKey: "fiction_cleanup_v2")
    }

    // MARK: 书架

    func reload() {
        books = db.allBooks()
        sources = db.allSources()
        marks = db.allMarks()
    }

    @discardableResult
    func addBook(_ book: Book, chapters: [Chapter]) -> Book {
        var b = book
        b.addedAt = Date().timeIntervalSince1970
        if let exist = books.first(where: { $0.id == b.id }) {
            b.addedAt = exist.addedAt
            b.translationEnabled = exist.translationEnabled
        }
        db.upsertBook(b)
        if !chapters.isEmpty { db.saveChapters(chapters, for: b.id) }
        reload()
        return b
    }

    func removeBook(_ id: String) {
        db.deleteBook(id); reload()
    }

    /// 批量移出书架
    func removeBooks(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        db.deleteBooks(Array(ids)); reload()
    }

    func setTranslation(_ bookId: String, enabled: Bool) {
        guard var b = books.first(where: { $0.id == bookId }) else { return }
        b.translationEnabled = enabled
        db.upsertBook(b)
        reload()
    }

    func setProgress(bookId: String, chapter: Int, paragraph: Int) {
        db.saveProgress(bookId: bookId, chapter: chapter, paragraph: paragraph)
    }

    func recordListen(bookId: String, bookTitle: String, chapter: Int, paragraph: Int) {
        db.saveListenHistory(bookId: bookId, bookTitle: bookTitle, chapter: chapter,
                             paragraph: paragraph, voiceKey: SpeechAudioCache.shared.voiceSignature)
    }
    func listenHistory() -> [ListenRecord] { db.allListenHistory() }

    func chapters(_ bookId: String) -> [Chapter] { db.chapters(bookId) }
    func paragraphs(_ bookId: String, chapter: Int) -> [Paragraph] { db.paragraphs(bookId, chapter: chapter) }
    func hasParagraphs(_ bookId: String, chapter: Int) -> Bool { db.hasParagraphs(bookId, chapter: chapter) }

    func ensureParagraphs(_ paragraphs: [Paragraph]) {
        db.saveParagraphs(paragraphs)
    }

    func cachedTranslation(_ pid: String) -> TranslationRecord? { db.translation(pid) }
    func cacheTranslation(_ text: String, pid: String, bookId: String, engine: String) {
        db.saveTranslation(TranslationRecord(paragraphId: pid, bookId: bookId,
                                             text: text, engine: engine))
    }

    func clearTranslation(_ pid: String) { db.clearTranslation(pid) }

    // MARK: 书签、笔记与全文检索

    func addMark(_ mark: Mark) { db.saveMark(mark); reload() }
    func deleteMark(_ id: String) { db.deleteMark(id); reload() }
    func searchParagraphs(_ keyword: String, bookId: String? = nil) -> [SearchResult] {
        db.searchParagraphs(keyword, bookId: bookId)
    }

    // MARK: 书源

    func replaceSources(_ list: [BookSource]) {
        db.saveSources(list); reload()
    }

    func setSourceEnabled(_ id: String, _ enabled: Bool) {
        var list = sources
        if let i = list.firstIndex(where: { $0.id == id }) { list[i].enabled = enabled }
        replaceSources(list)
    }

    func removeSource(_ id: String) {
        replaceSources(sources.filter { $0.id != id })
    }

    /// 首启 / 无书源 / 缺少新增内置公版馆藏时自动联网获取书源（含镜像、去重、失效检测）
    func bootstrapSourcesIfNeeded() {
        let missing = !sources.contains(where: { $0.id == ZijinGujiService.sourceId })
            || !sources.contains(where: { $0.id == ClassicCatalogService.sourceId })
            || !sources.contains(where: { $0.id == ShidianGujiService.sourceId })
            || !sources.contains(where: { $0.id == GuWenService.sourceId })
        guard sources.isEmpty || missing else { return }
        bootstrapping = true
        status = sources.isEmpty ? "正在启用内置公版古籍通道…" : "正在补充内置公版馆藏并刷新订阅…"
        let existing = sources
        BookSourceManager.shared.autoFetch { [weak self] list, message in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.replaceSources(self.merge(list, with: existing))
                self.status = message
                self.bootstrapping = false
            }
        }
    }

    func refreshSources(completion: @escaping (String) -> Void) {
        status = "正在刷新订阅…"
        let existing = sources
        BookSourceManager.shared.autoFetch(force: true) { [weak self] list, message in
            DispatchQueue.main.async {
                self?.replaceSources(self?.merge(list, with: existing) ?? list)
                self?.status = message
                completion(message)
            }
        }
    }

    /// 合并新拉取的源与本地已有源，保留用户的启用/禁用状态与自定义导入源
    private func merge(_ fresh: [BookSource], with existing: [BookSource]) -> [BookSource] {
        let map = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        var merged = fresh.map { s -> BookSource in
            var x = s
            if let old = map[s.id] { x.enabled = old.enabled }
            return x
        }
        for old in existing where !merged.contains(where: { $0.id == old.id }) { merged.append(old) }
        return merged.unique { $0.id }
    }
}
