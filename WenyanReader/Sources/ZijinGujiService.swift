import Foundation

/// 子衿古籍·公版馆藏（借鉴 https://github.com/jingweipro/zijin-guji-reader 的开放数据思路）。
/// 仅联网引用其公开馆藏目录与逐书正文（CC0 / CC BY-SA 4.0 / MIT 等逐书许可），
/// 不打包任何古籍内容进 IPA；搜索结果与简介中保留版本、署名与许可信息。
final class ZijinGujiService {
    static let shared = ZijinGujiService()
    static let sourceId = "builtin-zijin"
    static let sourceName = "子衿古籍·公版馆藏"

    private let catalogURLs = [
        "https://cdn.jsdelivr.net/gh/jingweipro/zijin-guji-data@main/catalog-sharing.json",
        "https://raw.githubusercontent.com/jingweipro/zijin-guji-data/main/catalog-sharing.json",
        "https://fastly.jsdelivr.net/gh/jingweipro/zijin-guji-data@main/catalog-sharing.json"
    ]
    private let contentBases = [
        "https://cdn.jsdelivr.net/gh/jingweipro/zijin-guji-data@main/books/",
        "https://raw.githubusercontent.com/jingweipro/zijin-guji-data/main/books/",
        "https://guji.wuyunliuqi.top/books/"
    ]
    private let lock = NSLock()
    private var catalog: [[String: Any]]?
    private typealias CatalogHandler = ([[String: Any]]?) -> Void
    private var pending: [CatalogHandler] = []
    private var loading = false
    private var bookCache: [String: [[String: Any]]] = [:]

    private init() {}

    // MARK: - 目录订阅（多镜像兜底，内存缓存）

    private func fetchCatalog(_ completion: @escaping ([[String: Any]]?) -> Void) {
        lock.lock()
        if let c = catalog { lock.unlock(); completion(c); return }
        pending.append(completion)
        if loading { lock.unlock(); return }
        loading = true
        lock.unlock()
        tryNext(0)
    }

    private func tryNext(_ index: Int) {
        guard index < catalogURLs.count else { finish(nil); return }
        HTTPClient.get(catalogURLs[index], timeout: 18) { [weak self] data, resp in
            guard let self = self else { return }
            if let d = data, let r = resp, (200...299).contains(r.statusCode),
               let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
               let books = obj["books"] as? [[String: Any]], !books.isEmpty {
                self.finish(books)
            } else {
                self.tryNext(index + 1)
            }
        }
    }

    private func finish(_ books: [[String: Any]]?) {
        lock.lock()
        if let b = books { catalog = b }
        loading = false
        let callbacks = pending
        pending = []
        lock.unlock()
        for c in callbacks { c(books) }
    }

    /// 书名直搜：本地过滤公开馆藏目录（含繁简两种写法）
    func search(_ key: String, completion: @escaping ([SearchHit]) -> Void) {
        fetchCatalog { books in
            guard let books = books else { completion([]); return }
            let k = key.trimmed
            let tr = ChineseConverter.toTraditional(k)
            let si = ChineseConverter.toSimplified(k)
            let out: [SearchHit] = books.filter { b in
                let title = b["title"] as? String ?? ""
                let edition = b["edition"] as? String ?? ""
                let id = b["id"] as? String ?? ""
                let hay = title + edition + id
                return hay.contains(k) || hay.contains(tr) || hay.contains(si)
            }.prefix(40).compactMap { b in
                guard let id = b["id"] as? String, let title = b["title"] as? String else { return nil }
                let edition = b["edition"] as? String ?? ""
                let licence = b["licence"] as? String ?? ""
                let credit = b["credit"] as? String ?? ""
                let intro = "版本：\(edition)｜许可：\(licence)｜署名：\(credit)"
                return SearchHit(id: "z_" + id.sha1, title: title,
                                 author: "子衿古籍·公版馆藏", intro: intro,
                                 bookUrl: "zijin://" + id,
                                 sourceId: ZijinGujiService.sourceId,
                                 sourceName: ZijinGujiService.sourceName)
            }
            completion(out)
        }
    }

    // MARK: - 正文（章节目录与段落）

    private func fetchBook(_ id: String, completion: @escaping ([[String: Any]]?) -> Void) {
        lock.lock()
        if let c = bookCache[id] { lock.unlock(); completion(c); return }
        lock.unlock()
        loadBook(id, 0, completion)
    }

    private func loadBook(_ id: String, _ index: Int, _ completion: @escaping ([[String: Any]]?) -> Void) {
        guard index < contentBases.count else { completion(nil); return }
        let url = contentBases[index] + id + "/content.json"
        HTTPClient.get(url, timeout: 20) { [weak self] data, resp in
            guard let self = self else { completion(nil); return }
            if let d = data, let r = resp, (200...299).contains(r.statusCode),
               let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
               let chapters = obj["chapters"] as? [[String: Any]], !chapters.isEmpty {
                self.lock.lock(); self.bookCache[id] = chapters; self.lock.unlock()
                completion(chapters)
            } else {
                self.loadBook(id, index + 1, completion)
            }
        }
    }

    func catalog(hit: SearchHit, bookId: String, completion: @escaping ([Chapter]) -> Void) {
        let id = hit.bookUrl.replacingOccurrences(of: "zijin://", with: "")
        fetchBook(id) { chapters in
            guard let chapters = chapters else { completion([]); return }
            completion(chapters.enumerated().map { i, c in
                Chapter(id: Chapter.pid(bookId, i), bookId: bookId, index: i,
                        title: c["title"] as? String ?? "第\(i + 1)篇",
                        url: "zijin-content://\(id)#\(i)")
            })
        }
    }

    func content(chapter: Chapter, completion: @escaping ([String]) -> Void) {
        let raw = chapter.url.replacingOccurrences(of: "zijin-content://", with: "")
        let parts = raw.components(separatedBy: "#")
        guard let id = parts.first, let idx = Int(parts.last ?? "0") else { completion([]); return }
        fetchBook(id) { chapters in
            guard let chapters = chapters, idx < chapters.count,
                  let blocks = chapters[idx]["blocks"] as? [[String: Any]] else { completion([]); return }
            var out: [String] = []
            for b in blocks {
                let main = b["main"] as? String ?? b["text"] as? String ?? ""
                for sentence in main.splitSentences { if sentence.count > 1 { out.append(sentence) } }
                // 夹注/注疏保留为独立段落，便于逐段译文与朗读
                for key in ["annotation", "commentary", "note"] {
                    if let note = b[key] as? String, note.count > 1 { out.append("〔注〕" + note.trimmed) }
                }
            }
            completion(out)
        }
    }
}
