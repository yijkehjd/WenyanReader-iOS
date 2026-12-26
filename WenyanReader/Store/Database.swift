import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 轻量 SQLite3 本地数据库：书架 / 章节 / 段落 / 译文缓存 / 进度 / 书源
final class Database {
    static let shared = Database()
    private var db: OpaquePointer?
    private let lock = NSLock()

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("wenyan.db").path
        if sqlite3_open(path, &db) == SQLITE_OK {
            sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        }
        createTables()
    }

    private func createTables() {
        let sql = """
        CREATE TABLE IF NOT EXISTS books(
          id TEXT PRIMARY KEY, title TEXT, author TEXT, intro TEXT, origin TEXT,
          sourceId TEXT, bookUrl TEXT, transEnabled INTEGER, lastChapter INTEGER,
          lastParagraph INTEGER, addedAt REAL);
        CREATE TABLE IF NOT EXISTS chapters(
          id TEXT PRIMARY KEY, bookId TEXT, idx INTEGER, title TEXT, url TEXT);
        CREATE INDEX IF NOT EXISTS idx_chapters ON chapters(bookId, idx);
        CREATE TABLE IF NOT EXISTS paragraphs(
          id TEXT PRIMARY KEY, bookId TEXT, chapterIdx INTEGER, idx INTEGER, text TEXT);
        CREATE INDEX IF NOT EXISTS idx_paras ON paragraphs(bookId, chapterIdx, idx);
        CREATE TABLE IF NOT EXISTS translations(
          pid TEXT PRIMARY KEY, bookId TEXT, text TEXT, engine TEXT, createdAt REAL);
        CREATE TABLE IF NOT EXISTS sources(
          id TEXT PRIMARY KEY, json TEXT);
        CREATE TABLE IF NOT EXISTS progress(
          bookId TEXT PRIMARY KEY, chapterIdx INTEGER, pIdx INTEGER);
        CREATE TABLE IF NOT EXISTS marks(
          id TEXT PRIMARY KEY, bookId TEXT, bookTitle TEXT, chapterIdx INTEGER,
          pIdx INTEGER, excerpt TEXT, note TEXT, createdAt REAL);
        CREATE INDEX IF NOT EXISTS idx_marks ON marks(bookId, chapterIdx, pIdx);
        CREATE TABLE IF NOT EXISTS listen_history(
          bookId TEXT PRIMARY KEY, bookTitle TEXT, chapterIdx INTEGER,
          pIdx INTEGER, voiceKey TEXT, lastAt REAL);
        """
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    @discardableResult
    func exec(_ sql: String, _ params: [String?] = []) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, params)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    func rows(_ sql: String, _ params: [String?] = []) -> [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, params)
        var out: [[String: String]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [String: String] = [:]
            let n = sqlite3_column_count(stmt)
            for i in 0..<Int32(n) {
                let name = String(cString: sqlite3_column_name(stmt, i))
                row[name] = sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
            }
            out.append(row)
        }
        return out
    }

    private func bind(_ stmt: OpaquePointer?, _ params: [String?]) {
        for (i, p) in params.enumerated() {
            if let p = p {
                sqlite3_bind_text(stmt, Int32(i + 1), p, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, Int32(i + 1))
            }
        }
    }
}

// MARK: - 类型化访问

extension Database {
    func allBooks() -> [Book] {
        rows("SELECT * FROM books ORDER BY addedAt DESC").map { r in
            Book(id: r["id"] ?? "", title: r["title"] ?? "", author: r["author"] ?? "",
                 intro: r["intro"] ?? "", origin: r["origin"] ?? "local",
                 sourceId: r["sourceId"] ?? "", bookUrl: r["bookUrl"] ?? "",
                 translationEnabled: (r["transEnabled"] ?? "0") == "1",
                 lastChapter: Int(r["lastChapter"] ?? "") ?? 0,
                 lastParagraph: Int(r["lastParagraph"] ?? "") ?? 0,
                 addedAt: Double(r["addedAt"] ?? "") ?? 0)
        }
    }

    func upsertBook(_ b: Book) {
        exec("INSERT OR REPLACE INTO books VALUES(?,?,?,?,?,?,?,?,?,?,?)",
             [b.id, b.title, b.author, b.intro, b.origin, b.sourceId, b.bookUrl,
              b.translationEnabled ? "1" : "0", String(b.lastChapter),
              String(b.lastParagraph), String(b.addedAt)])
    }

    func deleteBook(_ id: String) { deleteBooks([id]) }

    /// 批量删除（书架多选删除），单次事务内完成
    func deleteBooks(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        exec("BEGIN TRANSACTION")
        for id in ids {
            exec("DELETE FROM books WHERE id=?", [id])
            exec("DELETE FROM chapters WHERE bookId=?", [id])
            exec("DELETE FROM paragraphs WHERE bookId=?", [id])
            exec("DELETE FROM translations WHERE bookId=?", [id])
            exec("DELETE FROM progress WHERE bookId=?", [id])
            exec("DELETE FROM marks WHERE bookId=?", [id])
            exec("DELETE FROM listen_history WHERE bookId=?", [id])
        }
        exec("COMMIT")
    }

    func chapters(_ bookId: String) -> [Chapter] {
        rows("SELECT * FROM chapters WHERE bookId=? ORDER BY idx", [bookId]).map {
            Chapter(id: $0["id"] ?? "", bookId: bookId, index: Int($0["idx"] ?? "") ?? 0,
                    title: $0["title"] ?? "", url: $0["url"] ?? "")
        }
    }

    func saveChapters(_ chapters: [Chapter], for bookId: String) {
        exec("DELETE FROM chapters WHERE bookId=?", [bookId])
        for c in chapters {
            exec("INSERT OR REPLACE INTO chapters VALUES(?,?,?,?,?)",
                 [c.id, c.bookId, String(c.index), c.title, c.url])
        }
    }

    func paragraphs(_ bookId: String, chapter: Int) -> [Paragraph] {
        rows("SELECT * FROM paragraphs WHERE bookId=? AND chapterIdx=? ORDER BY idx",
             [bookId, String(chapter)]).map {
            Paragraph(id: $0["id"] ?? "", bookId: bookId,
                      chapterIndex: Int($0["chapterIdx"] ?? "") ?? 0,
                      index: Int($0["idx"] ?? "") ?? 0, text: $0["text"] ?? "")
        }
    }

    func hasParagraphs(_ bookId: String, chapter: Int) -> Bool {
        !rows("SELECT id FROM paragraphs WHERE bookId=? AND chapterIdx=? LIMIT 1",
              [bookId, String(chapter)]).isEmpty
    }

    func saveParagraphs(_ paragraphs: [Paragraph]) {
        for p in paragraphs {
            exec("INSERT OR REPLACE INTO paragraphs VALUES(?,?,?,?,?)",
                 [p.id, p.bookId, String(p.chapterIndex), String(p.index), p.text])
        }
    }

    func translation(_ pid: String) -> TranslationRecord? {
        guard let r = rows("SELECT * FROM translations WHERE pid=?", [pid]).first else { return nil }
        return TranslationRecord(paragraphId: pid, bookId: r["bookId"] ?? "",
                                 text: r["text"] ?? "", engine: r["engine"] ?? "free",
                                 createdAt: Double(r["createdAt"] ?? "") ?? 0)
    }

    func saveTranslation(_ t: TranslationRecord) {
        exec("INSERT OR REPLACE INTO translations VALUES(?,?,?,?,?)",
             [t.paragraphId, t.bookId, t.text, t.engine, String(t.createdAt)])
    }

    func clearTranslations(_ bookId: String) {
        exec("DELETE FROM translations WHERE bookId=?", [bookId])
    }

    func clearTranslation(_ pid: String) {
        exec("DELETE FROM translations WHERE pid=?", [pid])
    }

    func saveProgress(bookId: String, chapter: Int, paragraph: Int) {
        exec("INSERT OR REPLACE INTO progress VALUES(?,?,?)",
             [bookId, String(chapter), String(paragraph)])
        exec("UPDATE books SET lastChapter=?, lastParagraph=? WHERE id=?",
             [String(chapter), String(paragraph), bookId])
    }

    func allSources() -> [BookSource] {
        rows("SELECT json FROM sources").compactMap {
            guard let data = ($0["json"] ?? "").data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(BookSource.self, from: data)
        }
    }

    func saveSources(_ sources: [BookSource]) {
        exec("DELETE FROM sources")
        for s in sources {
            guard let data = try? JSONEncoder().encode(s), let json = String(data: data, encoding: .utf8) else { continue }
            exec("INSERT OR REPLACE INTO sources VALUES(?,?)", [s.id, json])
        }
    }

    // MARK: 书签 / 笔记 / 全文检索

    func allMarks() -> [Mark] {
        rows("SELECT * FROM marks ORDER BY createdAt DESC").map { r in
            Mark(id: r["id"] ?? "", bookId: r["bookId"] ?? "", bookTitle: r["bookTitle"] ?? "",
                 chapterIdx: Int(r["chapterIdx"] ?? "") ?? 0, pIdx: Int(r["pIdx"] ?? "") ?? 0,
                 excerpt: r["excerpt"] ?? "", note: r["note"] ?? "",
                 createdAt: Double(r["createdAt"] ?? "") ?? 0)
        }
    }

    func saveMark(_ m: Mark) {
        exec("INSERT OR REPLACE INTO marks VALUES(?,?,?,?,?,?,?,?)",
             [m.id, m.bookId, m.bookTitle, String(m.chapterIdx), String(m.pIdx),
              m.excerpt, m.note, String(m.createdAt)])
    }

    func deleteMark(_ id: String) { exec("DELETE FROM marks WHERE id=?", [id]) }

    // MARK: 听书历史（独立续听，借鉴 moyin-reader / legadoC）

    func saveListenHistory(bookId: String, bookTitle: String, chapter: Int, paragraph: Int, voiceKey: String) {
        exec("INSERT OR REPLACE INTO listen_history VALUES(?,?,?,?,?,?)",
             [bookId, bookTitle, String(chapter), String(paragraph), voiceKey, String(Date().timeIntervalSince1970)])
    }

    func allListenHistory() -> [ListenRecord] {
        rows("SELECT * FROM listen_history ORDER BY lastAt DESC LIMIT 30").map {
            ListenRecord(bookId: $0["bookId"] ?? "", bookTitle: $0["bookTitle"] ?? "",
                         chapterIdx: Int($0["chapterIdx"] ?? "") ?? 0,
                         pIdx: Int($0["pIdx"] ?? "") ?? 0,
                         voiceKey: $0["voiceKey"] ?? "",
                         lastAt: Double($0["lastAt"] ?? "") ?? 0)
        }
    }

    func deleteListenHistory(_ bookId: String) {
        exec("DELETE FROM listen_history WHERE bookId=?", [bookId])
    }

    func searchParagraphs(_ keyword: String, bookId: String? = nil) -> [SearchResult] {
        var sql = """
        SELECT p.bookId, p.chapterIdx, p.idx, p.text, b.title AS bookTitle, c.title AS chapterTitle
        FROM paragraphs p
        LEFT JOIN books b ON b.id = p.bookId
        LEFT JOIN chapters c ON c.bookId = p.bookId AND c.idx = p.chapterIdx
        WHERE p.text LIKE ?
        """
        var params: [String?] = ["%\(keyword)%"]
        if let bid = bookId { sql += " AND p.bookId = ?"; params.append(bid) }
        sql += " ORDER BY p.bookId, p.chapterIdx, p.idx LIMIT 120"
        return rows(sql, params).map { r in
            SearchResult(bookId: r["bookId"] ?? "", bookTitle: r["bookTitle"] ?? "",
                         chapterIdx: Int(r["chapterIdx"] ?? "") ?? 0,
                         chapterTitle: r["chapterTitle"] ?? "",
                         pIdx: Int(r["idx"] ?? "") ?? 0, text: r["text"] ?? "")
        }
    }
}
