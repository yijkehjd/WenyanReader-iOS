import Foundation
import SwiftUI

/// 业务门面：UI 只与它交互，所有持久化走 Database
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()
    @Published var books: [Book] = []
    @Published var sources: [BookSource] = []
    @Published var status: String = ""
    @Published var bootstrapping: Bool = false

    private let db = Database.shared

    private init() {
        books = db.allBooks()
        sources = db.allSources()
    }

    // MARK: 书架

    func reload() {
        books = db.allBooks()
        sources = db.allSources()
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

    func setTranslation(_ bookId: String, enabled: Bool) {
        guard var b = books.first(where: { $0.id == bookId }) else { return }
        b.translationEnabled = enabled
        db.upsertBook(b)
        reload()
    }

    func setProgress(bookId: String, chapter: Int, paragraph: Int) {
        db.saveProgress(bookId: bookId, chapter: chapter, paragraph: paragraph)
    }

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

    /// 首启 / 无书源时自动联网获取书源（含镜像、去重、失效检测）
    func bootstrapSourcesIfNeeded() {
        guard sources.isEmpty else { return }
        bootstrapping = true
        status = "正在自动获取公开书源…"
        BookSourceManager.shared.autoFetch { [weak self] list, message in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.replaceSources(list)
                self.status = message
                self.bootstrapping = false
            }
        }
    }

    func refreshSources(completion: @escaping (String) -> Void) {
        status = "正在刷新订阅…"
        BookSourceManager.shared.autoFetch(force: true) { [weak self] list, message in
            DispatchQueue.main.async {
                self?.replaceSources(list)
                self?.status = message
                completion(message)
            }
        }
    }
}
