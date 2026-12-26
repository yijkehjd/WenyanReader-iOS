import Foundation

struct OfflineBook {
    let title: String
    let author: String
    let intro: String
    let chapters: [(title: String, paragraphs: [String])]
}

/// 内置公开订阅、镜像、声明式兜底源与公版离线书库。
/// 不内置任何盗版内容：离线书库均为公有领域古籍，仅用于断网兜底演示。
enum BuiltinSources {
    static let wikisourceId = "builtin-wikisource"
    static let offlineId = "builtin-offline"

    /// 内置订阅：已按用户要求移除全部网络小说站订阅（yck-novel / lifves / yuedu / aoaostar 等）。
    /// 默认只使用下方内置公版古籍通道；用户仍可在「书源」页自行添加合规订阅，
    /// 但小说类站点与小说类搜索结果会被 ContentFilter 自动剔除。
    static let subscriptions: [String] = []

    /// 无网络订阅可用时的声明式兜底源（不含脚本）
    static func fallbackSources() -> [BookSource] {
        [
            BookSource(id: ClassicCatalogService.sourceId, name: ClassicCatalogService.sourceName,
                       url: "https://cdn.jsdelivr.net/gh/hanzhaodeng/chinese-ancient-text",
                       group: "内置·公版", enabled: true, searchUrl: "classic-catalog",
                       searchList: "", searchName: "", tocList: "", tocName: "",
                       contentRule: "", headers: [:], healthy: true,
                       lastCheck: Date().timeIntervalSince1970),
            BookSource(id: wikisourceId, name: "维基文库·公版古籍", url: "https://zh.wikisource.org",
                       group: "内置·公版", enabled: true, searchUrl: "wikisource-api",
                       searchList: "$.query.search[*]", searchName: "$.title",
                       tocList: "$.parse.sections[*]", tocName: "$.line",
                       contentRule: "$.parse.text.*", headers: [:], healthy: true,
                       lastCheck: Date().timeIntervalSince1970),
            BookSource(id: GuWenService.sourceId, name: GuWenService.sourceName,
                       url: "https://github.com/lhw828/GuWen",
                       group: "内置·公版", enabled: true, searchUrl: "guwen-catalog",
                       searchList: "", searchName: "", tocList: "", tocName: "",
                       contentRule: "", headers: [:], healthy: true,
                       lastCheck: Date().timeIntervalSince1970),
            BookSource(id: ZijinGujiService.sourceId, name: ZijinGujiService.sourceName,
                       url: "https://guji.wuyunliuqi.top",
                       group: "内置·公版", enabled: true, searchUrl: "zijin-catalog",
                       searchList: "$.books[*]", searchName: "$.title",
                       tocList: "$.chapters[*]", tocName: "$.title",
                       contentRule: "$.chapters[*].blocks[*].main", headers: [:], healthy: true,
                       lastCheck: Date().timeIntervalSince1970),
            BookSource(id: offlineId, name: "公版古籍·离线书库", url: "local://public-domain",
                       group: "内置·公版", enabled: true, searchUrl: "offline-catalog",
                       searchList: "", searchName: "", tocList: "", tocName: "",
                       contentRule: "", headers: [:], healthy: true,
                       lastCheck: Date().timeIntervalSince1970),
            BookSource(id: ShidianGujiService.sourceId, name: ShidianGujiService.sourceName,
                       url: "https://www.shidianguji.com",
                       group: "内置·官方网页通道", enabled: true, searchUrl: "shidian-index",
                       searchList: "", searchName: "", tocList: "", tocName: "",
                       contentRule: "", headers: [:], healthy: true,
                       lastCheck: Date().timeIntervalSince1970)
        ]
    }

    /// Legado 风格 JSON 书源解析。
    /// 兼容：数组 / {data:[]} / 单对象；新版规则组（字典或 JSON 字符串）/ 老式扁平字段；脚本源一律过滤。
    static func parseSources(_ data: Data) -> [BookSource] {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: []) else { return [] }
        var arr: [[String: Any]] = []
        if let a = json as? [[String: Any]] { arr = a }
        else if let d = json as? [String: Any] {
            if let a = d["data"] as? [[String: Any]] { arr = a }
            else if let a = d["sources"] as? [[String: Any]] { arr = a }
            else if d["bookSourceUrl"] != nil { arr = [d] }
        }
        var out: [BookSource] = []
        for d in arr {
            let raw = (try? JSONSerialization.data(withJSONObject: d, options: []))
                .flatMap { String(data: $0, encoding: .utf8) } ?? ""
            // 安全：含脚本的高风险源直接过滤
            if RuleSafety.containsScript(raw) { continue }
            let url = d["bookSourceUrl"] as? String ?? d["sourceUrl"] as? String ?? ""
            guard url.nonEmpty, url.hasPrefix("http") else { continue }
            let name = d["bookSourceName"] as? String ?? d["sourceName"] as? String ?? "未命名书源"
            // 新版 searchUrl；老式为 ruleSearchUrl，"-" 表示该源不提供搜索
            var searchUrl = d["searchUrl"] as? String ?? d["ruleSearchUrl"] as? String ?? ""
            if ["-", "null", "none"].contains(searchUrl.trimmed.lowercased()) { searchUrl = "" }
            guard searchUrl.nonEmpty else { continue }
            let sr = ruleDict(d["ruleSearch"])
            let tr = ruleDict(d["ruleToc"])
            let cr = ruleDict(d["ruleContent"])
            var headers: [String: String] = [:]
            if let h = d["header"] as? [String: String] { headers = h }
            else if let h = d["header"] as? String, let hd = h.data(using: .utf8),
                    let obj = (try? JSONSerialization.jsonObject(with: hd)) as? [String: String] { headers = obj }
            else if let ua = d["httpUserAgent"] as? String, ua.nonEmpty { headers["User-Agent"] = ua }
            let s = BookSource(
                id: "s_" + url.sha1, name: name, url: url,
                group: d["bookSourceGroup"] as? String ?? "网络订阅",
                enabled: (d["enabled"] as? Bool) ?? ((d["enable"] as? Bool) ?? true),
                searchUrl: searchUrl,
                searchList: pick([ruleString(sr["bookList"]), ruleString(d["ruleSearchList"])]),
                searchName: pick([ruleString(sr["name"]), ruleString(d["ruleSearchName"])]),
                searchAuthor: pick([ruleString(sr["author"]), ruleString(d["ruleSearchAuthor"])]),
                searchIntro: pick([ruleString(sr["intro"]), ruleString(d["ruleIntroduce"])]),
                searchBookUrl: pick([ruleString(sr["bookUrl"]), ruleString(d["ruleSearchNoteUrl"])]),
                tocList: pick([ruleString(tr["chapterList"]), ruleString(d["ruleChapterList"])]),
                tocName: pick([ruleString(tr["chapterName"]), ruleString(d["ruleChapterName"])]),
                tocUrl: pick([ruleString(tr["chapterUrl"]), ruleString(d["ruleChapterUrl"])]),
                contentRule: pick([ruleString(cr["content"]), ruleString(d["ruleBookContent"])]),
                headers: headers, healthy: true,
                lastCheck: Date().timeIntervalSince1970, rawJSON: raw)
            out.append(s)
        }
        return out
    }

    /// 新版 Legado 把 ruleSearch/ruleToc/ruleContent 序列化成 JSON 字符串；
    /// 容错把字符串里的裸换行/制表符还原成转义后再解析，绝不执行任何脚本。
    private static func ruleDict(_ v: Any?) -> [String: Any] {
        if let d = v as? [String: Any] { return d }
        guard let s = v as? String, s.trimmed.hasPrefix("{"), !RuleSafety.containsScript(s) else { return [:] }
        var t = s.trimmed
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        if let d = t.data(using: .utf8),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return o }
        // 少数导出把引号写成中文引号或带尾随逗号，做最后一层宽松修正
        t = t.replacingOccurrences(of: "，", with: ",").replacingOccurrences(of: ",}", with: "}")
        if let d = t.data(using: .utf8),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { return o }
        return [:]
    }

    private static func ruleString(_ v: Any?) -> String {
        if let s = v as? String { return normalizeRule(s) }
        if let d = v as? [String: Any] {
            for k in ["css", "path", "rule", "text", "xpath", "jsonPath", "value"] {
                if let s = d[k] as? String { return normalizeRule(s) }
            }
        }
        return ""
    }

    private static func pick(_ values: [String]) -> String {
        for v in values where v.nonEmpty { return v }
        return ""
    }

    /// 老式规则归一化：@JSon:$..x&&$..y → $..x；单竖线备选 | → ||；不动 ## 正则段
    private static func normalizeRule(_ raw: String) -> String {
        var r = raw.trimmed
        if r.isEmpty { return "" }
        if let range = r.range(of: "@JSon:", options: .caseInsensitive) {
            r = String(r[range.upperBound...])
            if let amp = r.range(of: "&&") { r = String(r[..<amp.lowerBound]) }
            r = r.trimmed
            if !r.hasPrefix("$") { r = "$" + r }
        }
        let segs = r.components(separatedBy: "##")
        var base = segs.first ?? r
        if base.contains("|") {
            base = base.replacingOccurrences(of: "||", with: "\u{0001}")
                       .replacingOccurrences(of: "|", with: "||")
                       .replacingOccurrences(of: "\u{0001}", with: "||")
        }
        return ([base] + Array(segs.dropFirst())).joined(separator: "##")
    }

    // MARK: - 公有领域离线书库（断网兜底，非盗版内容）

    static let offlineBooks: [OfflineBook] = [
        OfflineBook(title: "道德经", author: "老子", intro: "春秋·老子 著，公有领域古籍节选，用于离线阅读与断句/译文/朗读兜底演示。",
            chapters: [
                ("第一章", ["道可道，非常道。名可名，非常名。", "无名天地之始；有名万物之母。", "故常无欲，以观其妙；常有欲，以观其徼。", "此两者同出而异名，同谓之玄。玄之又玄，众妙之门。"]),
                ("第二章", ["天下皆知美之为美，斯恶已；皆知善之为善，斯不善已。", "故有无相生，难易相成，长短相形，高下相倾，音声相和，前后相随。", "是以圣人处无为之事，行不言之教。", "万物作焉而不辞，生而不有，为而不恃，功成而弗居。夫唯弗居，是以不去。"]),
                ("第八章", ["上善若水。水善利万物而不争，处众人之所恶，故几于道。", "居善地，心善渊，与善仁，言善信，政善治，事善能，动善时。", "夫唯不争，故无尤。"]),
                ("第九章", ["持而盈之，不如其已；揣而锐之，不可长保。", "金玉满堂，莫之能守；富贵而骄，自遗其咎。", "功遂身退，天之道也。"])
            ]),
        OfflineBook(title: "论语·学而", author: "孔子及其弟子", intro: "《论语》首篇节选，公有领域古籍。",
            chapters: [
                ("学而第一·一", ["子曰：学而时习之，不亦说乎？", "有朋自远方来，不亦乐乎？", "人不知而不愠，不亦君子乎？"]),
                ("学而第一·二", ["有子曰：其为人也孝弟，而好犯上者，鲜矣。", "不好犯上，而好作乱者，未之有也。", "君子务本，本立而道生。孝弟也者，其为仁之本与！"]),
                ("学而第一·三", ["子曰：巧言令色，鲜矣仁。"]),
                ("学而第一·四", ["曾子曰：吾日三省吾身：为人谋而不忠乎？与朋友交而不信乎？传不习乎？"])
            ]),
        OfflineBook(title: "岳阳楼记", author: "范仲淹", intro: "北宋·范仲淹，公有领域古文，适合体验沉郁/激昂情感朗读。",
            chapters: [
                ("正文", [
                    "庆历四年春，滕子京谪守巴陵郡。越明年，政通人和，百废具兴，乃重修岳阳楼，增其旧制，刻唐贤今人诗赋于其上，属予作文以记之。",
                    "予观夫巴陵胜状，在洞庭一湖。衔远山，吞长江，浩浩汤汤，横无际涯，朝晖夕阴，气象万千，此则岳阳楼之大观也。",
                    "若夫淫雨霏霏，连月不开，阴风怒号，浊浪排空，日星隐曜，山岳潜形，商旅不行，樯倾楫摧，薄暮冥冥，虎啸猿啼。",
                    "登斯楼也，则有去国怀乡，忧谗畏讥，满目萧然，感极而悲者矣。",
                    "至若春和景明，波澜不惊，上下天光，一碧万顷，沙鸥翔集，锦鳞游泳，岸芷汀兰，郁郁青青。",
                    "而或长烟一空，皓月千里，浮光跃金，静影沉璧，渔歌互答，此乐何极！",
                    "嗟夫！予尝求古仁人之心，或异二者之为，何哉？不以物喜，不以己悲。",
                    "先天下之忧而忧，后天下之乐而乐乎！噫！微斯人，吾谁与归？"
                ])
            ])
    ]
}
