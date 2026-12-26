import Foundation

/// 内置正规古籍书源：经史子集 / 蒙学 / 医籍共 62 部，均为公有领域典籍。
/// 数据来自开源公版精校仓库 hanzhaodeng/chinese-ancient-text（每部一个 JSON），
/// 仅按需联网获取单本，不打包任何正文进 IPA；目录清单内置于 App Bundle。
/// 这是本 App 的默认主力书源，不含任何网络小说站点。
final class ClassicCatalogService {
    static let shared = ClassicCatalogService()
    static let sourceId = "builtin-classic"
    static let sourceName = "中华古籍·公版精校"

    struct Meta {
        let title: String
        let category: String
        let file: String
    }
    private struct Article {
        let title: String
        let paragraphs: [String]
    }

    private let base: String
    private let books: [Meta]
    private let lock = NSLock()
    private var cache: [String: [Article]] = [:]
    private var loading: Set<String> = []
    private var pending: [String: [([Article]?) -> Void]] = [:]

    private init() {
        var b = "https://cdn.jsdelivr.net/gh/hanzhaodeng/chinese-ancient-text@master/"
        var list: [Meta] = []
        if let url = Bundle.main.url(forResource: "ClassicCatalog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let baseStr = obj["base"] as? String,
           let arr = obj["books"] as? [[String: Any]] {
            b = baseStr
            list = arr.compactMap { d in
                guard let t = d["title"] as? String, let f = d["file"] as? String else { return nil }
                return Meta(title: t, category: d["category"] as? String ?? "集", file: f)
            }
        }
        base = b
        books = list
    }

    /// CDN 镜像，主镜像不可达时自动切换
    private func urls(for file: String) -> [String] {
        [base + file,
         "https://fastly.jsdelivr.net/gh/hanzhaodeng/chinese-ancient-text@master/" + file,
         "https://raw.githubusercontent.com/hanzhaodeng/chinese-ancient-text/master/" + file]
    }

    // MARK: - 搜索（本地目录，支持简繁）
    func search(_ key: String) -> [SearchHit] {
        let k = key.trimmed
        guard k.nonEmpty else { return [] }
        let tr = ChineseConverter.toTraditional(k)
        let si = ChineseConverter.toSimplified(k)
        return books.filter { m in
            let t = m.title
            let st = ChineseConverter.toSimplified(t)
            let tt = ChineseConverter.toTraditional(t)
            return t.contains(k) || t.contains(tr) || t.contains(si)
                || st.contains(k) || tt.contains(k)
                || (k.count >= 2 && (k.contains(t) || k.contains(st)))
                || (k == m.category)
        }.prefix(40).map { m in
            SearchHit(id: "c_" + m.title.sha1, title: m.title,
                      author: m.category + " · 公版精校",
                      intro: "《\(m.title)》· \(m.category)部，公有领域古籍，结构化精校全文，支持逐段译文与朗读。",
                      bookUrl: "classic://" + m.file,
                      sourceId: ClassicCatalogService.sourceId,
                      sourceName: ClassicCatalogService.sourceName)
        }
    }

    var catalogCount: Int { books.count }

    // MARK: - 单本正文（按需下载 + 内存缓存 + 多镜像兜底）
    private func fetch(_ file: String, completion: @escaping ([Article]?) -> Void) {
        lock.lock()
        if let c = cache[file] { lock.unlock(); completion(c); return }
        pending[file, default: []].append(completion)
        if loading.contains(file) { lock.unlock(); return }
        loading.insert(file)
        lock.unlock()
        load(file, 0)
    }

    private func load(_ file: String, _ index: Int) {
        let list = urls(for: file)
        guard index < list.count else { finish(file, nil); return }
        HTTPClient.get(list[index], timeout: 20) { [weak self] data, resp in
            guard let self = self else { return }
            if let d = data, let r = resp, (200...299).contains(r.statusCode),
               let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
               let arts = obj["articles"] as? [[String: Any]] {
                let out: [Article] = arts.map { a in
                    let title = a["title"] as? String ?? "正文"
                    let ps = (a["content"] as? [String] ?? []).map { $0.trimmed }.filter { $0.count > 1 }
                    return Article(title: title, paragraphs: ps)
                }.filter { !$0.paragraphs.isEmpty }
                if !out.isEmpty { self.finish(file, out); return }
            }
            self.load(file, index + 1)
        }
    }

    private func finish(_ file: String, _ value: [Article]?) {
        lock.lock()
        if let v = value { cache[file] = v }
        loading.remove(file)
        let callbacks = pending[file] ?? []
        pending[file] = nil
        lock.unlock()
        for c in callbacks { c(value) }
    }

    private func fileOf(_ url: String) -> String {
        url.replacingOccurrences(of: "classic://", with: "")
    }

    // MARK: - 目录与正文
    func catalog(hit: SearchHit, bookId: String, completion: @escaping ([Chapter]) -> Void) {
        let file = fileOf(hit.bookUrl)
        fetch(file) { arts in
            guard let arts = arts, !arts.isEmpty else {
                completion([Chapter(id: Chapter.pid(bookId, 0), bookId: bookId, index: 0,
                                    title: hit.title, url: "classic://\(file)#0")])
                return
            }
            completion(arts.enumerated().map { i, a in
                Chapter(id: Chapter.pid(bookId, i), bookId: bookId, index: i,
                        title: a.title, url: "classic://\(file)#\(i)")
            })
        }
    }

    func content(chapter: Chapter, completion: @escaping ([String]) -> Void) {
        let raw = chapter.url.replacingOccurrences(of: "classic://", with: "")
        let parts = raw.components(separatedBy: "#")
        guard let file = parts.first, let idx = Int(parts.last ?? "0") else { completion([]); return }
        fetch(file) { arts in
            guard let arts = arts, idx < arts.count else {
                completion(["本章正文暂不可用（网络不可达），请稍后重试或切换书源。"])
                return
            }
            completion(arts[idx].paragraphs)
        }
    }
}
