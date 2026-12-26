import Foundation

// MARK: - 数据模型（全部可 Codable，便于本地持久化与书源 JSON 解析）

struct Book: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var author: String = ""
    var intro: String = ""
    var origin: String = "local"          // local / network / builtin
    var sourceId: String = ""
    var bookUrl: String = ""
    var translationEnabled: Bool = false
    var lastChapter: Int = 0
    var lastParagraph: Int = 0
    var addedAt: Double = Date().timeIntervalSince1970

    static func make(title: String, author: String = "", intro: String = "",
                     origin: String, sourceId: String = "", bookUrl: String = "") -> Book {
        Book(id: "b_" + (title + author + bookUrl).sha1, title: title, author: author,
             intro: intro, origin: origin, sourceId: sourceId, bookUrl: bookUrl)
    }
}

struct Chapter: Codable, Identifiable, Hashable {
    var id: String
    var bookId: String
    var index: Int
    var title: String
    var url: String = ""       // 网络源正文地址；本地书籍为空
    static func pid(_ bookId: String, _ index: Int) -> String { "\(bookId)#c\(index)" }
}

struct Paragraph: Codable, Identifiable, Hashable {
    var id: String
    var bookId: String
    var chapterIndex: Int
    var index: Int
    var text: String
    static func pid(_ bookId: String, _ c: Int, _ p: Int) -> String { "\(bookId)#p\(c)_\(p)" }
}

/// 听书历史：与阅读进度分离，供「继续听」与书架回顾
struct ListenRecord: Identifiable, Hashable {
    var id: String { bookId }
    let bookId: String
    let bookTitle: String
    let chapterIdx: Int
    let pIdx: Int
    let voiceKey: String
    let lastAt: Double
}

/// 声明式规则：只允许 CSS / XPath / JSONPath / 正则替换，不执行任何脚本
struct SourceRule: Codable, Hashable {
    var css: String?
    var xpath: String?
    var jsonPath: String?
    var regex: String?
    var replace: String?
    var attr: String?          // @href / @src / text
    var list: String?          // 列表选择器（bookList / chapterList）

    static func parse(_ raw: Any?) -> SourceRule {
        var r = SourceRule()
        if let s = raw as? String { r.css = s; r.list = s }
        else if let d = raw as? [String: Any] {
            r.css = d["css"] as? String ?? d["bookList"] as? String ?? d["chapterList"] as? String ?? d["content"] as? String
            r.xpath = d["xpath"] as? String
            r.jsonPath = d["jsonPath"] as? String ?? d["path"] as? String
            r.regex = d["regex"] as? String
            r.replace = d["replace"] as? String ?? d["replacement"] as? String
            r.attr = d["attr"] as? String
            r.list = d["list"] as? String ?? d["bookList"] as? String ?? d["chapterList"] as? String
        }
        return r
    }
}

struct BookSource: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var url: String                 // bookSourceUrl
    var group: String = ""
    var enabled: Bool = true
    var searchUrl: String = ""
    var searchList: String = ""
    var searchName: String = ""
    var searchAuthor: String = ""
    var searchIntro: String = ""
    var searchBookUrl: String = ""
    var tocList: String = ""
    var tocName: String = ""
    var tocUrl: String = ""
    var contentRule: String = ""
    var headers: [String: String] = [:]
    var healthy: Bool = true
    var lastCheck: Double = 0
    var rawJSON: String = ""        // 原始规则，便于后续规则扩展
}

struct SearchHit: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var author: String = ""
    var intro: String = ""
    var bookUrl: String = ""
    var sourceId: String = ""
    var sourceName: String = ""
}

struct TranslationRecord: Codable, Hashable {
    var paragraphId: String
    var bookId: String
    var text: String
    var engine: String = "free"
    var createdAt: Double = Date().timeIntervalSince1970
}

/// 书签 / 读书笔记（借鉴子衿古籍阅读器的「个人读书」）
struct Mark: Codable, Identifiable, Hashable {
    var id: String
    var bookId: String
    var bookTitle: String
    var chapterIdx: Int
    var pIdx: Int
    var excerpt: String
    var note: String
    var createdAt: Double = Date().timeIntervalSince1970
}

/// 全文检索结果
struct SearchResult: Identifiable, Hashable {
    var id: String { "\(bookId)#\(chapterIdx)_\(pIdx)" }
    var bookId: String
    var bookTitle: String
    var chapterIdx: Int
    var chapterTitle: String
    var pIdx: Int
    var text: String
}

enum ReadingTheme: Int, Codable, CaseIterable {
    case paper = 0, sepia = 1, ink = 2, night = 3, vermilion = 4
    var name: String { ["素纸", "旧笺", "青墨", "夜读", "宣白朱栏"][rawValue] }
    var background: String { ["F7F3EA", "EDE0C8", "DCE6E3", "1C1C1E", "FBF5E9"][rawValue] }
    var foreground: String { ["2B2B2B", "4A3B2A", "22332F", "E6E2D8", "2A2320"][rawValue] }
    var secondary: String { ["7A7367", "8A7458", "5B706B", "9A968C", "9B6A55"][rawValue] }
    var dark: Bool { self == .night }
}

enum SpeechMode: Int, Codable, CaseIterable {
    case original = 0, translated = 1, both = 2
    var name: String { ["原文朗读", "译文朗读", "先原文后译文"][rawValue] }
}

enum Emotion: String, Codable {
    case calm = "舒缓", inspired = "激昂", gloomy = "沉郁", tragic = "悲怆", neutral = "平和"
    var edgeStyle: String {
        switch self {
        case .calm: return "gentle"
        case .inspired: return "excited"
        case .gloomy: return "sad"
        case .tragic: return "sad"
        case .neutral: return "general"
        }
    }
    var pitch: String {
        switch self {
        case .inspired: return "+18%"
        case .tragic: return "-12%"
        case .gloomy: return "-8%"
        default: return "+0%"
        }
    }
    var rateBoost: String {
        switch self { case .inspired: return "+12%"; case .tragic: return "-10%"; default: return "+0%" }
    }
}

// MARK: - 小工具

extension String {
    var sha1: String {
        // 轻量稳定哈希（仅用于生成稳定本地 ID，不涉及安全用途）
        var h: UInt64 = 1469598103934665603
        for b in utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return String(format: "%016llx", h)
    }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: Bool { !trimmed.isEmpty }
}

extension Array {
    func unique<T: Hashable>(by key: (Element) -> T) -> [Element] {
        var seen = Set<T>(); var out: [Element] = []
        for e in self where !seen.contains(key(e)) { seen.insert(key(e)); out.append(e) }
        return out
    }
}
