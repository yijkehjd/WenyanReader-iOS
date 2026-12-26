import Foundation

/// 内容守门：按用户要求只保留正规文学 / 古籍，剔除网络小说站点与小说类结果。
/// 内置公版通道（builtin-*）永远放行；用户自定义导入的合规源仍可用。
enum ContentFilter {
    /// 网络小说站点 / 聚合订阅特征
    private static let siteMarks = [
        "笔趣阁", "顶点小说", "八一中文", "新笔趣", "小说网", "小说阅读网", "起点中文",
        "纵横中文", "番茄小说", "七猫", "飞卢", "创世中文", "晋江", "潇湘", "17k", "17K",
        "书旗", "掌阅", "阅文", "追书", "宜搜", "塔读", "磨铁", "红薯", "看书", "落霞",
        "yckceo", "yck-novel", "lifves", "aoaostar", "yeyulingfeng", "yuedu", "shuyuan",
        "biquge", "xbiquge", "novel", "fanqie", "qimao", "read/sources"
    ]

    /// 网络小说题材 / 营销话术特征（古籍书名不会命中）
    private static let fictionMarks = [
        "穿越", "重生", "系统", "赘婿", "斗罗", "斗破", "修真", "玄幻", "都市", "网游",
        "异世", "直播", "签到", "无敌", "爽文", "总裁", "弃少", "兵王", "校花", "龙王",
        "战神", "开局", "洪荒", "末世", "快穿", "甜宠", "霸总", "废柴", "逆袭", "打脸",
        "金手指", "灵气复苏", "全民转职", "宠妻", "神医", "仙帝", "神尊", "至尊", "狂婿",
        "最新章节", "无弹窗", "全文免费", "txt下载", "连载", "完本", "番外", "免费阅读",
        "章节目录", "笔趣", "小说", "网文", "作者：", "起点", "书旗"
    ]

    private static func contains(_ text: String, _ marks: [String]) -> Bool {
        let lower = text.lowercased()
        for m in marks where lower.contains(m.lowercased()) { return true }
        return false
    }

    /// 书源是否属于网络小说站（用于清理历史遗留订阅源）
    static func isFictionSource(_ s: BookSource) -> Bool {
        if s.id.hasPrefix("builtin-") { return false }
        return contains(s.url + " " + s.name + " " + s.group, siteMarks)
    }

    /// 搜索结果是否应剔除
    static func isFictionHit(_ h: SearchHit) -> Bool {
        if h.sourceId.hasPrefix("builtin-") { return false }
        return contains(h.title + " " + h.intro + " " + h.sourceName, fictionMarks)
            || contains(h.sourceName, siteMarks)
    }

    /// 结果排序：内置公版古籍优先，其次子衿馆藏 / 维基文库，最后其他合规源
    static func rank(_ hits: [SearchHit]) -> [SearchHit] {
        func score(_ h: SearchHit) -> Int {
            if h.sourceId == ClassicCatalogService.sourceId { return 0 }
            if h.sourceId == ZijinGujiService.sourceId { return 1 }
            if h.sourceId == GuWenService.sourceId { return 2 }      // 中华古籍库 15694 部
            if h.sourceId == BuiltinSources.wikisourceId { return 3 }
            if h.sourceId == ShidianGujiService.sourceId { return 9 } // 网页跳转通道排最后
            if h.sourceId.hasPrefix("builtin-") { return 4 }
            return 5
        }
        return hits.sorted { score($0) < score($1) }
    }
}
