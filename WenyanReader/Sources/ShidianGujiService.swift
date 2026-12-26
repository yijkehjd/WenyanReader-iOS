import Foundation

/// 识典古籍（北大—字节跳动数字人文开放实验室）合规接入通道。
///
/// 为什么不能「把网站上的书全部内置」：
/// 1) robots.txt 对 `User-agent: *` 为 `Disallow: /`，仅向搜索引擎开放 sitemap；
/// 2) 站点是纯前端 SPA，正文由带风控签名的私有 `/api/ancientlib/*` 接口下发，没有公开 API；
/// 3) 已整理 5 万部以上古籍，OCR / 自动标点 / 校勘 / 文白翻译等「整理层」受著作权保护，
///    批量抓取并再分发既不合规，也远超 IPA 体积与「零账号零费用」约束；
/// 4) 第三方调研同样结论：识典古籍未发现官方开放渠道，适用作人工阅读界面，不可批量抓取。
///
/// 因此采用官方公开的 sitemap 搜索落地页索引（2868 条书名/词条 + 常用典籍补充），
/// 只内置**书名与跳转链接**，不打包任何正文。用户点击后跳转识典古籍官方网页阅读，
/// 既满足「在 App 内搜到并直达」的需求，又尊重站点规则与整理者权益。
final class ShidianGujiService {
    static let shared = ShidianGujiService()
    static let sourceId = "builtin-shidian"
    static let sourceName = "识典古籍·官方网页"
    static let officialURL = "https://www.shidianguji.com/?page_from=searching_page"

    private struct Item {
        let title: String
        let isBook: Bool
    }
    private let items: [Item]

    private init() {
        var list: [Item] = []
        if let url = Bundle.main.url(forResource: "ShidianIndex", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let arr = obj["items"] as? [[String: Any]] {
            list = arr.compactMap { d in
                guard let t = d["t"] as? String, !t.isEmpty else { return nil }
                return Item(title: t, isBook: (d["b"] as? Int ?? 0) == 1)
            }
        }
        items = list
    }

    var indexCount: Int { items.count }
    var bookCount: Int { items.filter { $0.isBook }.count }

    /// 官方站内搜索页（任意关键词）
    static func searchURL(_ key: String) -> String {
        "https://www.shidianguji.com/search/" +
        (key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key)
    }

    /// 本地索引检索：简繁双向、书名优先、词条补充，最多 12 条
    func search(_ key: String) -> [SearchHit] {
        let k = key.trimmed
        guard k.count >= 2 else { return [] }
        let simp = ChineseConverter.toSimplified(k)
        let trad = ChineseConverter.toTraditional(k)
        func match(_ t: String) -> Bool {
            let s = ChineseConverter.toSimplified(t)
            let r = ChineseConverter.toTraditional(t)
            return t.contains(k) || t.contains(simp) || t.contains(trad)
                || s.contains(k) || r.contains(k) || s.contains(simp)
                || (k.count >= 2 && (k.contains(t) || k.contains(s)))
        }
        let found = items.filter { match($0.title) }
        let sorted = found.sorted { a, b in
            if a.isBook != b.isBook { return a.isBook }
            if a.title.count != b.title.count { return a.title.count < b.title.count }
            return a.title < b.title
        }
        return Array(sorted.prefix(12)).map { it in
            SearchHit(id: "s_" + it.title.sha1,
                      title: it.title,
                      author: it.isBook ? "识典古籍 · 网页阅读" : "识典古籍 · 相关词条",
                      intro: it.isBook
                        ? "识典古籍收录典籍。点击跳转官方网页阅读（含图文对照、繁简、译文、听书），本站不缓存其正文。"
                        : "识典古籍站内词条，点击跳转官方检索页查阅相关典籍。",
                      bookUrl: ShidianGujiService.searchURL(it.title),
                      sourceId: ShidianGujiService.sourceId,
                      sourceName: ShidianGujiService.sourceName)
        }
    }

    /// 兜底：即使索引未命中，也提供一次直达官方站内搜索的入口
    func fallbackHit(_ key: String) -> SearchHit {
        SearchHit(id: "s_fallback_" + key.sha1,
                  title: "在识典古籍中搜索「\(key)」",
                  author: "识典古籍 · 官方网页",
                  intro: "5 万余部古籍、图文对照与文白翻译，点击跳转官方检索页。",
                  bookUrl: ShidianGujiService.searchURL(key),
                  sourceId: ShidianGujiService.sourceId,
                  sourceName: ShidianGujiService.sourceName)
    }
}
