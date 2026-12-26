import Foundation

/// 中华古籍库·殆知阁古文全集（lhw828/GuWen）公版古籍通道。
/// 站点共 15694 部，按十藏 / 187 个子类分级收录；本 App 只内置「书名 + 分类 + 路径」索引，
/// 正文按章节分页按需联网读取，不打包任何正文进 IPA，并保留原仓库署名。
final class GuWenService {
    static let shared = GuWenService()
    static let sourceId = "builtin-guwen"
    static let sourceName = "中华古籍库·殆知阁"

    struct Meta {
        let title: String
        let group: String
        let sub: String
        var path: String { group + "/" + (sub.isEmpty ? "" : sub + "/") + title }
    }

    private let base: String
    private let alt: String
    private let books: [Meta]
    private let lock = NSLock()
    private var cache: [String: [String]] = [:]      // "path#page" -> 段落
    private var pageCount: [String: Int] = [:]        // path -> 总页数
    private var loading: Set<String> = []
    private var pending: [String: [([String]?) -> Void]] = [:]

    private init() {
        var b = "https://raw.githubusercontent.com/lhw828/GuWen/main/"
        var a = "https://fastly.jsdelivr.net/gh/lhw828/GuWen@main/"
        var list: [Meta] = []
        if let url = Bundle.main.url(forResource: "GuWenCatalog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let groups = obj["groups"] as? [String],
           let subs = obj["subs"] as? [String],
           let arr = obj["books"] as? [[Any]] {
            b = obj["base"] as? String ?? b
            a = obj["alt"] as? String ?? a
            list = arr.compactMap { row in
                guard row.count >= 3, let t = row[0] as? String,
                      let gi = row[1] as? Int, let si = row[2] as? Int,
                      gi >= 0, gi < groups.count else { return nil }
                let sub = si >= 0 && si < subs.count ? subs[si] : ""
                return Meta(title: t, group: groups[gi], sub: sub)
            }
        }
        base = b
        alt = a
        books = list
    }

    var catalogCount: Int { books.count }

    private func url(_ path: String, page: Int) -> [String] {
        let file = (page <= 1 ? path : path + "_page\(page)") + ".html"
        guard let encoded = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return [] }
        return [base + encoded, alt + encoded]
    }

    // MARK: - 搜索（本地目录，支持简繁）
    func search(_ key: String) -> [SearchHit] {
        let k = key.trimmed
        guard k.nonEmpty else { return [] }
        let ks = ChineseConverter.toSimplified(k)
        let kt = ChineseConverter.toTraditional(k)
        var exact: [Meta] = []
        var prefix: [Meta] = []
        var contain: [Meta] = []
        for m in books {
            let t = m.title
            if t == k || t == ks || t == kt { exact.append(m); continue }
            if t.hasPrefix(k) || t.hasPrefix(ks) || t.hasPrefix(kt) { prefix.append(m); continue }
            if t.contains(k) || t.contains(ks) || t.contains(kt) || (k.count >= 2 && k.contains(t)) {
                contain.append(m); continue
            }
            let st = ChineseConverter.toSimplified(t)
            if st.contains(k) || st.contains(ks) || (ks.count >= 2 && st.contains(kt)) { contain.append(m) }
        }
        return Array((exact + prefix + contain).prefix(40)).map { m in
            SearchHit(id: "g_" + m.path.sha1, title: m.title,
                      author: m.group + " · " + (m.sub.isEmpty ? "古籍" : m.sub),
                      intro: "《\(m.title)》· \(m.group)\(m.sub.isEmpty ? "" : "／" + m.sub)，中华古籍库·殆知阁公版古籍全文，支持逐段译文与连续听书。",
                      bookUrl: "guwen://" + m.path,
                      sourceId: GuWenService.sourceId,
                      sourceName: GuWenService.sourceName)
        }
    }

    // MARK: - 目录（读取首页得到总页数）
    func catalog(hit: SearchHit, bookId: String, completion: @escaping ([Chapter]) -> Void) {
        let path = pathOf(hit.bookUrl)
        fetch(path: path, page: 1) { [weak self] paras in
            guard let self = self else { return }
            let n: Int
            if paras == nil { n = 1 }
            else {
                self.lock.lock(); let c = self.pageCount[path] ?? 1; self.lock.unlock()
                n = c
            }
            completion((0..<n).map { i in
                Chapter(id: Chapter.pid(bookId, i), bookId: bookId, index: i,
                        title: n == 1 ? hit.title : "\(hit.title) · 第 \(i + 1) 页",
                        url: "guwen://\(path)#\(i + 1)")
            })
        }
    }

    // MARK: - 正文
    func content(chapter: Chapter, completion: @escaping ([String]) -> Void) {
        let raw = chapter.url.replacingOccurrences(of: "guwen://", with: "")
        let parts = raw.components(separatedBy: "#")
        let path = parts.first ?? ""
        let page = Int(parts.last ?? "1") ?? 1
        fetch(path: path, page: page) { paras in
            completion(paras ?? ["本章正文暂不可用（网络不可达），请稍后重试。"])
        }
    }

    // MARK: - 下载与缓存
    private func pathOf(_ url: String) -> String { url.replacingOccurrences(of: "guwen://", with: "") }

    private func fetch(path: String, page: Int, completion: @escaping ([String]?) -> Void) {
        let key = "\(path)#\(page)"
        lock.lock()
        if let c = cache[key] { lock.unlock(); completion(c); return }
        pending[key, default: []].append(completion)
        if loading.contains(key) { lock.unlock(); return }
        loading.insert(key)
        lock.unlock()
        load(path: path, page: page, index: 0)
    }

    private func load(path: String, page: Int, index: Int) {
        let urls = url(path, page: page)
        guard index < urls.count else { finish(path: path, page: page, nil); return }
        HTTPClient.text(urls[index], timeout: 18) { [weak self] body in
            guard let self = self else { return }
            if let body = body, body.contains("class=\"content\"") {
                let paras = self.paragraphs(body)
                if !paras.isEmpty {
                    if let m = self.totalPages(body) {
                        self.lock.lock(); self.pageCount[path] = min(200, max(1, m)); self.lock.unlock()
                    }
                    self.finish(path: path, page: page, paras); return
                }
            }
            self.load(path: path, page: page, index: index + 1)
        }
    }

    private func finish(path: String, page: Int, _ value: [String]?) {
        let key = "\(path)#\(page)"
        lock.lock()
        if let v = value { cache[key] = v }
        loading.remove(key)
        let callbacks = pending[key] ?? []
        pending[key] = nil
        lock.unlock()
        for c in callbacks { c(value) }
    }

    private func totalPages(_ html: String) -> Int? {
        guard let r = try? NSRegularExpression(pattern: "共\\s*(\\d+)\\s*页"),
              let m = r.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(m.range(at: 1), in: html) else { return nil }
        return Int(html[range])
    }

    /// 取出 <div class="content"> 正文，规整全角空格与换行后切成适中段落
    private func paragraphs(_ html: String) -> [String] {
        guard let r = html.range(of: "class=\"content\""),
              let start = html.range(of: ">", range: r.upperBound..<html.endIndex)?.upperBound,
              let end = html.range(of: "</div>", range: start..<html.endIndex)?.lowerBound else { return [] }
        let body = String(html[start..<end]).stripHTML
        var out: [String] = []
        for rawLine in body.components(separatedBy: .newlines) {
            var line = rawLine.replacingOccurrences(of: "\u{3000}", with: " ").trimmed
            while line.contains("  ") { line = line.replacingOccurrences(of: "  ", with: " ") }
            if line.isEmpty { continue }
            if line.count <= 120 { out.append(line); continue }
            var buf = ""
            for ch in line {
                buf.append(ch)
                if (ch == "。" || ch == "！" || ch == "？") && buf.count >= 60 {
                    out.append(buf.trimmed); buf = ""
                }
            }
            if !buf.trimmed.isEmpty { out.append(buf.trimmed) }
        }
        return out.filter { $0.count > 1 }
    }
}
