import Foundation

struct LocalBookPayload {
    var book: Book
    var chapters: [Chapter]
    var paragraphs: [Paragraph]
}

/// 本地 TXT / EPUB 导入：编码识别、章节与段落切分
enum LocalImporter {
    static func importFile(url: URL, completion: @escaping (LocalBookPayload?, String) -> Void) {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { completion(nil, "文件读取失败"); return }
        let ext = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent
        let payload: LocalBookPayload?
        if ext == "epub" { payload = parseEPUB(data, name: name) }
        else { payload = parseTXT(data, name: name) }
        DispatchQueue.main.async {
            completion(payload, payload == nil ? "解析失败，请确认文件格式为 TXT / EPUB" : "导入成功")
        }
    }

    // MARK: - TXT

    static func parseTXT(_ data: Data, name: String) -> LocalBookPayload? {
        let text = HTTPClient.decode(data)
        guard text.trimmed.nonEmpty else { return nil }
        let book = Book.make(title: name, author: "本地导入", intro: "本地 TXT 文件，已自动识别编码并切分章节段落。", origin: "local")
        let blocks = splitChapters(text)
        let rule = RuleEngine.shared
        var chapters: [Chapter] = []
        var paragraphs: [Paragraph] = []
        for (ci, block) in blocks.enumerated() {
            chapters.append(Chapter(id: Chapter.pid(book.id, ci), bookId: book.id,
                                    index: ci, title: block.title, url: ""))
            var texts: [String] = []
            for line in block.body.components(separatedBy: .newlines) {
                let t = line.trimmed
                if t.isEmpty { continue }
                if t.count > 160 {
                    // 长行按句末标点切成合理段落
                    var buf = ""
                    for ch in t {
                        buf.append(ch)
                        if "。！？；!?;".contains(ch), buf.count >= 12 { texts.append(buf); buf = "" }
                    }
                    if buf.trimmed.nonEmpty { texts.append(buf) }
                } else { texts.append(t) }
            }
            if texts.isEmpty, block.body.nonEmpty { texts = rule.extractParagraphs(block.body) }
            for (pi, t) in texts.enumerated() {
                paragraphs.append(Paragraph(id: Paragraph.pid(book.id, ci, pi), bookId: book.id,
                                            chapterIndex: ci, index: pi, text: t.trimmed))
            }
        }
        if chapters.isEmpty { return nil }
        return LocalBookPayload(book: book, chapters: chapters, paragraphs: paragraphs)
    }

    private struct TextBlock { let title: String; let body: String }

    /// 章节识别：第X章/回/卷/篇/节、Chapter N、卷一 等；无匹配时按段落数自动分章
    private static func splitChapters(_ text: String) -> [TextBlock] {
        let lines = text.components(separatedBy: .newlines)
        let pattern = "^\\s*(第[零〇一二三四五六七八九十百千两0-9]{1,8}[章回卷篇部集节][^\\n]{0,40}|Chapter\\s+\\d+[^\\n]{0,40}|卷[零〇一二三四五六七八九十百0-9]{1,6}[^\\n]{0,40})\\s*$"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [TextBlock(title: "全文", body: text)]
        }
        var result: [TextBlock] = []
        var currentTitle = "开篇"
        var currentLines: [String] = []
        for line in lines {
            let ns = line as NSString
            let m = re.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length))
            if let m = m {
                if !currentLines.isEmpty {
                    result.append(TextBlock(title: currentTitle, body: currentLines.joined(separator: "\n")))
                }
                currentTitle = ns.substring(with: m.range(at: 1)).trimmed
                currentLines = []
            } else { currentLines.append(line) }
        }
        if !currentLines.isEmpty { result.append(TextBlock(title: currentTitle, body: currentLines.joined(separator: "\n"))) }
        if result.isEmpty { return [TextBlock(title: "全文", body: text)] }
        // 单章过长时按 60 行自动分卷，便于阅读与进度记忆
        if result.count == 1, lines.count > 140 {
            var chunks: [TextBlock] = []
            let all = lines.filter { !$0.trimmed.isEmpty }
            let size = 60
            var i = 0
            while i < all.count {
                let part = Array(all[i..<min(i + size, all.count)])
                chunks.append(TextBlock(title: "第\(chunks.count + 1)节", body: part.joined(separator: "\n")))
                i += size
            }
            return chunks
        }
        return result
    }

    // MARK: - EPUB

    static func parseEPUB(_ data: Data, name: String) -> LocalBookPayload? {
        let files = MiniZIP.unzip(data)
        guard !files.isEmpty else { return nil }
        var opfPath = ""
        if let container = files["META-INF/container.xml"], let s = String(data: container, encoding: .utf8) {
            opfPath = firstMatch(s, pattern: "rootfile[^>]*full-path=[\"']([^\"']+)[\"']") ?? ""
        }
        if opfPath.isEmpty { opfPath = files.keys.first { $0.hasSuffix(".opf") } ?? "" }
        let base = (opfPath as NSString).deletingLastPathComponent
        let opf = files[opfPath].flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let title = firstMatch(opf, pattern: "<dc:title[^>]*>([^<]+)</dc:title>")?.stripHTML ?? name
        let author = firstMatch(opf, pattern: "<dc:creator[^>]*>([^<]+)</dc:creator>")?.stripHTML ?? "本地导入"
        var manifest: [String: String] = [:]
        for m in matches(opf, pattern: "<item\\s+[^>]*>", options: []) {
            guard let id = firstMatch(m, pattern: "id=[\"']([^\"']+)[\"']"),
                  let href = firstMatch(m, pattern: "href=[\"']([^\"']+)[\"']") else { continue }
            manifest[id] = base.isEmpty ? href : (base as NSString).appendingPathComponent(href)
        }
        var spine: [String] = []
        if let spineStr = firstMatch(opf, pattern: "<spine[^>]*>([\\s\\S]*?)</spine>") {
            for m in matches(spineStr, pattern: "<itemref\\s+[^>]*>", options: []) {
                if let id = firstMatch(m, pattern: "idref=[\"']([^\"']+)[\"']") { spine.append(id) }
            }
        }
        if spine.isEmpty { spine = Array(manifest.keys.prefix(40)) }
        let rule = RuleEngine.shared
        let book = Book.make(title: title.trimmed, author: author, intro: "本地 EPUB 文件，已按 spine 顺序解析章节。", origin: "local")
        var chapters: [Chapter] = []
        var paragraphs: [Paragraph] = []
        for (ci, id) in spine.enumerated() {
            guard let path = manifest[id], let file = files[path],
                  let html = String(data: file, encoding: .utf8) else { continue }
            let head = firstMatch(html, pattern: "<h[1-4][^>]*>([\\s\\S]*?)</h[1-4]>")?.stripHTML
            let chapterTitle = (head?.nonEmpty == true ? head! : "第 \(ci + 1) 章").trimmed
            chapters.append(Chapter(id: Chapter.pid(book.id, chapters.count), bookId: book.id,
                                    index: chapters.count, title: chapterTitle, url: ""))
            let texts = rule.extractParagraphs(html)
            for (pi, t) in texts.enumerated() {
                paragraphs.append(Paragraph(id: Paragraph.pid(book.id, chapters.count - 1, pi),
                                            bookId: book.id, chapterIndex: chapters.count - 1,
                                            index: pi, text: t))
            }
        }
        if chapters.isEmpty { return nil }
        return LocalBookPayload(book: book, chapters: chapters, paragraphs: paragraphs)
    }

    private static func matches(_ s: String, pattern: String, options: NSRegularExpression.Options) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }

    private static func firstMatch(_ s: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}
