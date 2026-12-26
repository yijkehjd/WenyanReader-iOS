import Foundation

/// 通用 HTTP 客户端：超时控制、编码自动识别（UTF-8 / GB18030）
enum HTTPClient {
    static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8), !s.isEmpty { return s }
        // GB18030 = kCFStringEncodingGB_18030_2000 对应的 NSStringEncoding
        let gb = String.Encoding(rawValue: 0x80000632)
        if let s = String(data: data, encoding: gb) { return s }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    static func get(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval = 9,
                    completion: @escaping (Data?, HTTPURLResponse?) -> Void) {
        guard let url = URL(string: urlString), url.scheme == "http" || url.scheme == "https" else {
            completion(nil, nil); return
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 WenyanReader/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            completion(data, resp as? HTTPURLResponse)
        }.resume()
    }

    static func text(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval = 9,
                     completion: @escaping (String?) -> Void) {
        get(urlString, headers: headers, timeout: timeout) { data, resp in
            guard let d = data, let r = resp, (200...299).contains(r.statusCode) else { completion(nil); return }
            completion(decode(d))
        }
    }

    static func postJSON(_ urlString: String, body: [String: Any], headers: [String: String] = [:],
                         timeout: TimeInterval = 20, completion: @escaping (Data?, HTTPURLResponse?) -> Void) {
        guard let url = URL(string: urlString), let data = try? JSONSerialization.data(withJSONObject: body) else {
            completion(nil, nil); return
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = data
        URLSession.shared.dataTask(with: req) { d, r, _ in completion(d, r as? HTTPURLResponse) }.resume()
    }

    /// Legado 书源 ",{...}" 中的表单 POST 搜索
    static func postForm(_ urlString: String, body: String, headers: [String: String] = [:],
                         timeout: TimeInterval = 12, completion: @escaping (String?) -> Void) {
        guard let url = URL(string: urlString), url.scheme == "http" || url.scheme == "https" else {
            completion(nil); return
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 WenyanReader/1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body.data(using: .utf8)
        URLSession.shared.dataTask(with: req) { d, r, _ in
            guard let d = d, let resp = r as? HTTPURLResponse, (200...299).contains(resp.statusCode) else {
                completion(nil); return
            }
            completion(decode(d))
        }.resume()
    }
}

/// 书名直搜 / 目录 / 正文：聚合多个可用书源，内置公版通道在「没有任何书源」时也可用
final class NetworkBookService {
    static let shared = NetworkBookService()
    private let rule = RuleEngine.shared
    private init() {}

    // MARK: - 搜索

    func search(keyword: String, sources: [BookSource], completion: @escaping ([SearchHit], String) -> Void) {
        let key = keyword.trimmed
        guard key.nonEmpty else { completion([], "请输入书名"); return }
        // 探活结果不参与搜索过滤，避免国内站点 4 秒超时被误判为失效
        let enabled = sources.filter { $0.enabled }
        // 健康源优先，多通道聚合（订阅内置后可用源大幅增加）
        let legado = Array(enabled.filter { !$0.id.hasPrefix("builtin-") }
            .sorted { ($0.healthy ? 1 : 0) > ($1.healthy ? 1 : 0) }
            .prefix(14))
        let group = DispatchGroup()
        let lock = NSLock()
        var hits: [SearchHit] = []
        var channels = 0
        var responded = 0

        func collect(_ items: [SearchHit], _ ok: Bool) {
            lock.lock(); hits.append(contentsOf: items); if ok { channels += 1 }; lock.unlock()
        }
        func markResponded() { lock.lock(); responded += 1; lock.unlock() }

        let hasWiki = enabled.contains(where: { $0.id == BuiltinSources.wikisourceId })
        let hasOffline = enabled.contains(where: { $0.id == BuiltinSources.offlineId })
        let hasZijin = enabled.contains(where: { $0.id == ZijinGujiService.sourceId })
        let hasClassic = enabled.contains(where: { $0.id == ClassicCatalogService.sourceId })
        let hasShidian = enabled.contains(where: { $0.id == ShidianGujiService.sourceId })
        let hasGuWen = enabled.contains(where: { $0.id == GuWenService.sourceId })
        let attempted = legado.count + (hasWiki ? 1 : 0) + (hasOffline ? 1 : 0)
            + (hasZijin ? 1 : 0) + (hasClassic ? 1 : 0) + (hasShidian ? 1 : 0) + (hasGuWen ? 1 : 0)

        for s in legado {
            group.enter()
            searchInSource(key, source: s) { items, ok in
                collect(items, !items.isEmpty); if ok { markResponded() }; group.leave()
            }
        }
        if hasWiki {
            group.enter()
            searchWikisource(key) { items in
                collect(items, !items.isEmpty); if !items.isEmpty { markResponded() }; group.leave()
            }
        }
        if hasOffline {
            group.enter()
            collect(searchOffline(key), true); markResponded(); group.leave()
        }
        if hasClassic {
            group.enter()
            let items = ClassicCatalogService.shared.search(key)
            collect(items, !items.isEmpty)
            if !items.isEmpty { markResponded() }
            group.leave()
        }
        if hasZijin {
            group.enter()
            ZijinGujiService.shared.search(key) { items in
                collect(items, !items.isEmpty)
                if !items.isEmpty { markResponded() }
                group.leave()
            }
        }
        if hasShidian {
            group.enter()
            let items = ShidianGujiService.shared.search(key)
            collect(items, !items.isEmpty)
            if !items.isEmpty { markResponded() }
            group.leave()
        }
        if hasGuWen {
            group.enter()
            let items = GuWenService.shared.search(key)
            collect(items, !items.isEmpty)
            if !items.isEmpty { markResponded() }
            group.leave()
        }

        group.notify(queue: .global()) {
            // 只保留正规文学 / 古籍，剔除网络小说结果；公版古籍通道优先展示
            var merged = ContentFilter.rank(hits.unique { "\($0.title)|\($0.author)|\($0.bookUrl)" }
                .filter { !ContentFilter.isFictionHit($0) })
            // 没有任何可读结果时，至少给出识典古籍官方站内检索直达入口
            if hasShidian, merged.isEmpty { merged.append(ShidianGujiService.shared.fallbackHit(key)) }
            let msg = merged.isEmpty
                ? "未找到《\(key)》：尝试 \(attempted) 个通道，\(responded) 个返回内容，\(channels) 个有结果。内置典籍含《千字文》《黄帝内经》《论语》等，可换简繁写法再试"
                : "聚合 \(attempted) 个通道（\(responded) 个响应），找到 \(merged.count) 条正规典籍结果（网络小说已过滤；带「网页阅读」的条目跳转识典古籍官方站）"
            DispatchQueue.main.async { completion(merged, msg) }
        }
    }

    private func searchInSource(_ key: String, source: BookSource, completion: @escaping ([SearchHit], Bool) -> Void) {
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
        let raw = source.searchUrl
        var template = raw
        var cfg: [String: Any] = [:]
        // Legado 的 ",{...}" 后缀是请求配置（method/body/charset），声明式子集只取这些字段，绝不执行脚本
        if let comma = raw.range(of: ",{") {
            template = String(raw[..<comma.lowerBound])
            let cfgText = "{" + String(raw[comma.upperBound...])
            if let d = cfgText.data(using: .utf8),
               let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { cfg = o }
        } else if let at = raw.range(of: "@") {
            // 老式书源 "相对路径@searchkey=searchKey|char=gbk"：@ 之后是表单体与编码声明
            let tail = String(raw[at.upperBound...])
            if tail.contains("=") && !tail.contains("://") {
                template = String(raw[..<at.lowerBound])
                let pieces = tail.components(separatedBy: "|")
                cfg = ["method": "POST", "body": pieces.first ?? ""]
            }
        }
        let values: [String: String] = ["key": encoded, "keyword": encoded, "searchKey": encoded, "k": encoded,
                                        "page": "1", "pageIndex": "1", "searchPage": "1", "pn": "1"]
        // 老式书源用字面占位符 searchKey / searchPage，而不是 {{key}}
        let fill: (String) -> String = { t in
            RuleEngine.fillTemplate(t, values: values)
                .replacingOccurrences(of: "searchKey", with: encoded)
                .replacingOccurrences(of: "searchPage", with: "1")
        }
        // searchUrl 常为相对路径，必须与书源域名拼接
        let url = RuleEngine.absoluteURL(fill(template), base: source.url)
        let method = (cfg["method"] as? String ?? "GET").uppercased()
        let formBody = fill(cfg["body"] as? String ?? "")
        let fetch: (@escaping (String?) -> Void) -> Void = { done in
            if method == "POST" && !formBody.isEmpty {
                HTTPClient.postForm(url, body: formBody, headers: source.headers, timeout: 10, completion: done)
            } else {
                HTTPClient.text(url, headers: source.headers, timeout: 10, completion: done)
            }
        }
        fetch { [weak self] bodyText in
            guard let self = self, let body = bodyText else { completion([], false); return }
            let listRule = source.searchList.isEmpty ? "body" : source.searchList
            let items = self.rule.fragments(body, selector: listRule)
            let fragments = items.isEmpty ? self.rule.apply(listRule, content: body) : items
            var out: [SearchHit] = []
            for f in fragments.prefix(20) {
                let name = self.rule.apply(source.searchName.isEmpty ? "@text" : source.searchName, content: f).first ?? ""
                let author = self.rule.apply(source.searchAuthor, content: f).first ?? ""
                let intro = self.rule.apply(source.searchIntro, content: f).first ?? ""
                var bookUrl = self.rule.apply(source.searchBookUrl.isEmpty ? "@href" : source.searchBookUrl, content: f).first ?? ""
                if name.trimmed.isEmpty { continue }
                bookUrl = RuleEngine.absoluteURL(bookUrl, base: url)
                if bookUrl.isEmpty { bookUrl = url }
                out.append(SearchHit(id: "h_" + (name + bookUrl).sha1, title: name.trimmed,
                                     author: author.trimmed, intro: intro.trimmed,
                                     bookUrl: bookUrl, sourceId: source.id, sourceName: source.name))
            }
            completion(out, true)
        }
    }

    /// 维基文库公共 API：公有领域古籍，免 Key
    private func searchWikisource(_ key: String, completion: @escaping ([SearchHit]) -> Void) {
        let q = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
        let url = "https://zh.wikisource.org/w/api.php?action=query&list=search&srsearch=\(q)&srlimit=20&format=json"
        HTTPClient.text(url, timeout: 9) { body in
            guard let body = body, let data = body.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let query = obj["query"] as? [String: Any],
                  let arr = query["search"] as? [[String: Any]] else { completion([]); return }
            let out: [SearchHit] = arr.compactMap { item in
                guard let title = item["title"] as? String else { return nil }
                let page = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
                return SearchHit(id: "w_" + title.sha1, title: title,
                                 author: "维基文库·公版", intro: (item["snippet"] as? String ?? "").stripHTML,
                                 bookUrl: "https://zh.wikisource.org/wiki/\(page)",
                                 sourceId: BuiltinSources.wikisourceId, sourceName: "维基文库·公版古籍")
            }
            completion(out)
        }
    }

    private func searchOffline(_ key: String) -> [SearchHit] {
        BuiltinSources.offlineBooks.filter {
            $0.title.contains(key) || key.contains($0.title) || $0.author.contains(key)
        }.map { b in
            SearchHit(id: "o_" + b.title.sha1, title: b.title, author: b.author,
                      intro: b.intro, bookUrl: "offline://" + b.title,
                      sourceId: BuiltinSources.offlineId, sourceName: "公版古籍·离线书库")
        }
    }

    // MARK: - 加书（目录）

    func fetchBook(hit: SearchHit, sources: [BookSource], completion: @escaping (Book, [Chapter]) -> Void) {
        catalog(hit: hit, sources: sources) { chapters in
            let book = Book.make(title: hit.title, author: hit.author, intro: hit.intro,
                                 origin: hit.sourceId.hasPrefix("builtin-") ? "builtin" : "network",
                                 sourceId: hit.sourceId, bookUrl: hit.bookUrl)
            completion(book, chapters)
        }
    }

    func catalog(hit: SearchHit, sources: [BookSource], completion: @escaping ([Chapter]) -> Void) {
        let bookId = Book.make(title: hit.title, author: hit.author, intro: hit.intro,
                               origin: "", sourceId: hit.sourceId, bookUrl: hit.bookUrl).id
        if hit.sourceId == BuiltinSources.offlineId {
            let title = hit.bookUrl.replacingOccurrences(of: "offline://", with: "")
            guard let b = BuiltinSources.offlineBooks.first(where: { $0.title == title }) else { completion([]); return }
            completion(b.chapters.enumerated().map { i, c in
                Chapter(id: Chapter.pid(bookId, i), bookId: bookId, index: i, title: c.title,
                        url: "offline://\(title)#\(i)")
            })
            return
        }
        if hit.sourceId == BuiltinSources.wikisourceId {
            catalogWikisource(hit: hit, bookId: bookId, completion: completion)
            return
        }
        if hit.sourceId == ZijinGujiService.sourceId {
            ZijinGujiService.shared.catalog(hit: hit, bookId: bookId, completion: completion)
            return
        }
        if hit.sourceId == ClassicCatalogService.sourceId {
            ClassicCatalogService.shared.catalog(hit: hit, bookId: bookId, completion: completion)
            return
        }
        if hit.sourceId == GuWenService.sourceId {
            GuWenService.shared.catalog(hit: hit, bookId: bookId, completion: completion)
            return
        }
        guard let source = sources.first(where: { $0.id == hit.sourceId }) else {
            completion([Chapter(id: Chapter.pid(bookId, 0), bookId: bookId, index: 0, title: "正文", url: hit.bookUrl)])
            return
        }
        HTTPClient.text(hit.bookUrl, headers: source.headers, timeout: 9) { [weak self] body in
            guard let self = self, let body = body else {
                completion([Chapter(id: Chapter.pid(bookId, 0), bookId: bookId, index: 0, title: "正文", url: hit.bookUrl)]); return
            }
            let frags = self.rule.fragments(body, selector: source.tocList.isEmpty ? "a" : source.tocList)
            var out: [Chapter] = []
            for f in frags.prefix(600) {
                let name = self.rule.apply(source.tocName.isEmpty ? "@text" : source.tocName, content: f).first ?? ""
                var u = self.rule.apply(source.tocUrl.isEmpty ? "@href" : source.tocUrl, content: f).first ?? ""
                u = RuleEngine.absoluteURL(u, base: hit.bookUrl)
                if name.trimmed.isEmpty { continue }
                let i = out.count
                out.append(Chapter(id: Chapter.pid(bookId, i), bookId: bookId, index: i,
                                   title: name.trimmed, url: u.isEmpty ? hit.bookUrl : u))
            }
            if out.isEmpty {
                out = [Chapter(id: Chapter.pid(bookId, 0), bookId: bookId, index: 0, title: "正文", url: hit.bookUrl)]
            }
            completion(out)
        }
    }

    private func catalogWikisource(hit: SearchHit, bookId: String, completion: @escaping ([Chapter]) -> Void) {
        let page = hit.title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? hit.title
        let url = "https://zh.wikisource.org/w/api.php?action=parse&page=\(page)&prop=sections&format=json"
        HTTPClient.text(url, timeout: 9) { body in
            guard let body = body, let data = body.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let parse = obj["parse"] as? [String: Any],
                  let sections = parse["sections"] as? [[String: Any]], !sections.isEmpty else {
                completion([Chapter(id: Chapter.pid(bookId, 0), bookId: bookId, index: 0, title: hit.title,
                                    url: "wikisource://\(page)#0")]); return
            }
            completion(sections.enumerated().map { i, s in
                let idx = s["index"] as? String ?? "\(i)"
                return Chapter(id: Chapter.pid(bookId, i), bookId: bookId, index: i,
                        title: (s["line"] as? String ?? "第\(i + 1)节").stripHTML,
                        url: "wikisource://\(page)#\(idx)")
            })
        }
    }

    // MARK: - 正文

    func content(book: Book, chapter: Chapter, sources: [BookSource], completion: @escaping ([Paragraph]) -> Void) {
        func make(_ texts: [String]) -> [Paragraph] {
            texts.enumerated().map { i, t in
                Paragraph(id: Paragraph.pid(book.id, chapter.index, i), bookId: book.id,
                          chapterIndex: chapter.index, index: i, text: t.trimmed)
            }.filter { $0.text.nonEmpty }
        }
        if let b = BuiltinSources.offlineBooks.first(where: { chapter.url.hasPrefix("offline://" + $0.title) }),
           let idx = Int(chapter.url.components(separatedBy: "#").last ?? "0"), idx < b.chapters.count {
            completion(make(b.chapters[idx].paragraphs)); return
        }
        if chapter.url.hasPrefix("wikisource://") {
            let raw = chapter.url.replacingOccurrences(of: "wikisource://", with: "")
            let parts = raw.components(separatedBy: "#")
            let page = parts.first ?? ""
            let section = parts.last ?? "0"
            let url = "https://zh.wikisource.org/w/api.php?action=parse&page=\(page)&section=\(section)&prop=text&format=json"
            HTTPClient.text(url, timeout: 12) { [weak self] body in
                guard let self = self, let body = body, let data = body.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let parse = obj["parse"] as? [String: Any],
                      let text = parse["text"] as? [String: Any], let html = text["*"] as? String else {
                    completion(make(["本章正文暂不可用，请稍后重试或切换书源。"])); return
                }
                completion(make(self.rule.extractParagraphs(html)))
            }
            return
        }
        if chapter.url.hasPrefix("zijin-content://") {
            ZijinGujiService.shared.content(chapter: chapter) { texts in
                completion(make(texts.isEmpty ? ["本章正文暂不可用，请稍后重试。"] : texts))
            }
            return
        }
        if chapter.url.hasPrefix("classic://") {
            ClassicCatalogService.shared.content(chapter: chapter) { texts in
                completion(make(texts.isEmpty ? ["本章正文暂不可用，请稍后重试或切换书源。"] : texts))
            }
            return
        }
        if chapter.url.hasPrefix("guwen://") {
            GuWenService.shared.content(chapter: chapter) { texts in
                completion(make(texts))
            }
            return
        }
        let source = sources.first(where: { $0.id == book.sourceId })
        HTTPClient.text(chapter.url, headers: source?.headers ?? [:], timeout: 12) { [weak self] body in
            guard let self = self, let body = body else {
                completion(make(["本章正文暂不可用（网络不可达），已保留离线缓存。"])); return
            }
            let values = self.rule.apply(source?.contentRule.isEmpty == false ? source!.contentRule : "body", content: body)
            var texts: [String] = []
            for v in values { texts.append(contentsOf: v.splitParagraphs) }
            completion(make(texts.isEmpty ? self.rule.extractParagraphs(body) : texts))
        }
    }
}

extension String {
    var stripHTML: String {
        replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").trimmed
    }
    var splitParagraphs: [String] {
        components(separatedBy: CharacterSet.newlines).map { $0.trimmed }.filter { $0.count > 1 }
    }
}
