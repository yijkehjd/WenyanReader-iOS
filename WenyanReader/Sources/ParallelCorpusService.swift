import Foundation

extension Notification.Name {
    /// 按需扩展语料加载完成，阅读页应重新计算本章译文
    static let wenyanCorpusReady = Notification.Name("wenyan.corpus.ready")
}

/// BangBOOM/Classical-Chinese 古文—现代文平行语料（按句分行严格对齐，96 万句）。
/// 仓库约 69 MB，全量打包进 IPA 不合理；这里按当前书名「按需联网取一部书」，
/// 命中即用人工整理的权威译文，未命中才回退本机规则意译。
/// 短篇章与高频短句已在构建时精选进 Bitext.json 离线内置。
final class ParallelCorpusService {
    static let shared = ParallelCorpusService()

    struct Entry {
        let title: String
        let src: String
        let dst: String
        let heavy: Bool
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var alias: [String: String] = [:]
    private var base = "https://raw.githubusercontent.com/BangBOOM/Classical-Chinese/master/data/"
    private var alt = "https://fastly.jsdelivr.net/gh/BangBOOM/Classical-Chinese@master/data/"
    /// title -> (归一化文言句 -> 现代译文)
    private var tables: [String: [String: String]] = [:]
    private var order: [String] = []
    private var loading: Set<String> = []
    private let cacheDir: URL?

    var catalogCount: Int { entries.count }
    var loadedCount: Int { lock.lock(); defer { lock.unlock() }; return tables.count }

    private init() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ParallelCorpus", isDirectory: true)
        cacheDir = dir
        if let dir = dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        if let url = Bundle.main.url(forResource: "ParallelCorpusCatalog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            base = obj["base"] as? String ?? base
            alt = obj["alt"] as? String ?? alt
            alias = obj["alias"] as? [String: String] ?? [:]
            if let arr = obj["pairs"] as? [[String: Any]] {
                entries = arr.compactMap { d in
                    guard let t = d["title"] as? String,
                          let s = d["src"] as? String,
                          let g = d["dst"] as? String else { return nil }
                    return Entry(title: t, src: s, dst: g,
                                 heavy: t == "短篇章和资治通鉴")
                }
            }
        }
    }

    private static func key(_ s: String) -> String {
        let simp = ChineseConverter.toSimplified(s)
        var out = ""
        for u in simp.unicodeScalars {
            let v = u.value
            if (v >= 0x3400 && v <= 0x9FFF) || (v >= 0xF900 && v <= 0xFAFF) {
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    private static func plain(_ s: String) -> String {
        var t = ChineseConverter.toSimplified(s).trimmed
        t = t.replacingOccurrences(of: "[《》「」（）()·•\\s　]", with: "", options: .regularExpression)
        // 去掉常见的卷次 / 篇次后缀，如「史记卷一」「黄帝内经素问上」
        t = t.replacingOccurrences(of: "(第?[0-9一二三四五六七八九十百]+[卷篇章节回部集])+$", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "(全集|全译|译注|注释|今译|白话|原文|校正|足本)$", with: "", options: .regularExpression)
        return t
    }

    func entry(for bookTitle: String) -> Entry? {
        var t = Self.plain(bookTitle)
        if let a = alias[t] { t = a }
        guard !t.isEmpty else { return nil }
        // 精确 > 书名包含条目 > 条目包含书名
        if let e = entries.first(where: { Self.plain($0.title) == t }) { return e }
        if let e = entries.first(where: { !$0.heavy && t.contains(Self.plain($0.title)) }) { return e }
        if let e = entries.first(where: { !$0.heavy && Self.plain($0.title).contains(t) && t.count >= 2 }) { return e }
        return nil
    }

    /// 按当前书名预取一部平行语料；已加载 / 正在加载 / 超大混合文件直接跳过
    func prefetch(bookTitle: String) {
        guard let e = entry(for: bookTitle), !e.heavy else { return }
        lock.lock()
        if tables[e.title] != nil || loading.contains(e.title) { lock.unlock(); return }
        loading.insert(e.title)
        lock.unlock()
        load(e) { [weak self] ok in
            guard let self = self else { return }
            self.lock.lock(); self.loading.remove(e.title); self.lock.unlock()
            if ok { NotificationCenter.default.post(name: .wenyanCorpusReady, object: e.title) }
        }
    }

    private func url(_ base: String, _ file: String) -> String {
        base + (file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file)
    }

    private func fetch(_ file: String, completion: @escaping (String?) -> Void) {
        func readLocal() -> String? {
            guard let dir = cacheDir else { return nil }
            return try? String(contentsOf: dir.appendingPathComponent(file.sha1 + ".txt"), encoding: .utf8)
        }
        if let s = readLocal() { completion(s); return }
        HTTPClient.text(url(base, file), timeout: 90) { [weak self] s in
            if let s = s, s.count > 200 {
                self?.save(file, s)
                completion(s); return
            }
            guard let self = self else { completion(nil); return }
            HTTPClient.text(self.url(self.alt, file), timeout: 90) { s2 in
                if let s2 = s2, s2.count > 200 { self.save(file, s2) }
                completion(s2)
            }
        }
    }

    private func save(_ file: String, _ text: String) {
        guard let dir = cacheDir else { return }
        try? text.write(to: dir.appendingPathComponent(file.sha1 + ".txt"), atomically: true, encoding: .utf8)
    }

    private func load(_ e: Entry, completion: @escaping (Bool) -> Void) {
        let group = DispatchGroup()
        var src: String?, dst: String?
        group.enter(); fetch(e.src) { s in src = s; group.leave() }
        group.enter(); fetch(e.dst) { s in dst = s; group.leave() }
        group.notify(queue: .global(qos: .utility)) { [weak self] in
            guard let self = self, let a = src, let b = dst else { completion(false); return }
            let A = a.split(separator: "\n").map(String.init)
            let B = b.split(separator: "\n").map(String.init)
            guard A.count == B.count, A.count > 100 else { completion(false); return }
            var map: [String: String] = [:]
            map.reserveCapacity(min(A.count, 200000))
            for (i, x) in A.enumerated() {
                let k = Self.key(x)
                let v = B[i].trimmed
                if k.count >= 2 && k.count <= 120 && v.count >= 2 && v.count <= 400 && map[k] == nil {
                    map[k] = v
                }
            }
            guard !map.isEmpty else { completion(false); return }
            self.lock.lock()
            self.tables[e.title] = map
            self.order.append(e.title)
            // 只保留最近 2 部，避免内存占用过高
            while self.order.count > 2 {
                let old = self.order.removeFirst()
                self.tables.removeValue(forKey: old)
            }
            self.lock.unlock()
            completion(true)
        }
    }

    /// 逐句查扩展语料；全部句子都有权威译文时才返回，避免半句文言半句白话
    func translate(_ text: String) -> String? {
        lock.lock(); let snapshot = tables; lock.unlock()
        guard !snapshot.isEmpty else { return nil }
        let sentences = Self.split(text)
        guard !sentences.isEmpty else { return nil }
        var parts: [String] = []
        for s in sentences {
            let k = Self.key(s)
            guard k.count >= 2, let hit = snapshot.values.lazy.compactMap({ $0[k] }).first else { return nil }
            parts.append(hit)
        }
        let out = parts.joined().trimmed
        return out.nonEmpty ? out : nil
    }

    func lookup(_ sentence: String) -> String? {
        let k = Self.key(sentence)
        guard k.count >= 2 else { return nil }
        lock.lock(); let snapshot = tables; lock.unlock()
        return snapshot.values.lazy.compactMap { $0[k] }.first
    }

    private static func split(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let marks: Set<Character> = ["。", "！", "？", "；", "，", "：", "、"]
        for ch in text {
            cur.append(ch)
            if marks.contains(ch) {
                let t = cur.trimmed
                if t.count > 1 { out.append(t) }
                cur = ""
            }
        }
        if cur.trimmed.count > 1 { out.append(cur.trimmed) }
        return out.isEmpty ? [text] : out
    }
}
