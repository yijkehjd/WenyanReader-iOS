import Foundation

/// 本机翻译引擎：零网络、零 Key、零费用、即时返回，绝不出现「一直正在翻译」。
/// 1) 内置权威古译今对照库（NiuTrans Classical-Modern CC0 + Scagin/CCTC MIT +
///    BangBOOM/Classical-Chinese 句级节选，分 Bitext.json / BitextExtN.json 多片加载）；
/// 2) 按需扩展平行语料（ParallelCorpusService，覆盖 96 万句）；
/// 3) 未命中的句子用文言虚词 / 句式规则做通顺意译；
/// 4) 在线大模型通道默认停用，仅用户显式开启时做可选异步精译，且有质量门禁。
final class LocalTranslationEngine {
    static let shared = LocalTranslationEngine()

    /// key = 去标点 + 繁转简后的文言句；value = 现代汉语译文
    private var bitext: [String: String] = [:]
    fileprivate let rules: [(String, String)]

    private init() {
        // 主库 + 若干扩展分片（每片约 1.5MB，兼顾打包体积与加载速度）
        let names = ["Bitext"] + (1...12).map { "BitextExt\($0)" }
        for name in names {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String]] else { continue }
            for pair in arr where pair.count >= 2 {
                let k = LocalTranslationEngine.norm(pair[0])
                if k.count >= 2 && bitext[k] == nil { bitext[k] = pair[1] }
            }
        }
        // 按长度降序，扫描时优先匹配长词，避免链式二次替换把译文改坏
        rules = LocalTranslationEngine.wordMap.sorted { $0.0.count > $1.0.count }
    }

    /// 归一化：繁体转简体 + 只保留汉字（忽略标点、空格、异体标点差异）
    static func norm(_ s: String) -> String {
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

    var hasCorpus: Bool { !bitext.isEmpty }
    var corpusCount: Int { bitext.count }

    /// 返回 (译文, 是否「全部句子」都命中权威对照)
    /// 语料按「句号/分号/问号/叹号」分句，故先按同粒度整句查表，再回退细粒度切分与规则意译。
    func translateWithMatch(_ text: String) -> (String, Bool) {
        let sentences = coarseSplit(text)
        guard !sentences.isEmpty else { return ("", false) }
        var parts: [String] = []
        var allAuthoritative = true
        for s in sentences {
            let key = LocalTranslationEngine.norm(s)
            // 1) 整句权威译文：按需扩展平行语料 → 内置对照库
            if key.count >= 2, let hit = ParallelCorpusService.shared.lookup(s) {
                parts.append(hit); continue
            }
            if key.count >= 2, let hit = bitext[key] {
                parts.append(hit); continue
            }
            // 2) 句内包含已收录的整句时直接采用权威译文
            if let hit = contained(key) { parts.append(hit); continue }
            // 3) 细粒度逐句 + 文言规则意译（本句非全权威覆盖）
            allAuthoritative = false
            var sub: [String] = []
            for t in split(s) {
                let k = LocalTranslationEngine.norm(t)
                if k.count >= 2, let hit = bitext[k] { sub.append(hit); continue }
                if let hit = contained(k) { sub.append(hit); continue }
                sub.append(GuwenRules.render(t))
            }
            parts.append(sub.joined())
        }
        return (parts.joined().trimmed, allAuthoritative && !parts.isEmpty)
    }

    /// 子串命中：用有限长度的子串反查，避免对 8 万条语料做 O(n) 全表扫描
    private func contained(_ key: String) -> String? {
        guard key.count >= 8 else { return nil }
        let chars = Array(key)
        let hi = min(24, chars.count)
        guard hi >= 8 else { return nil }
        for n in stride(from: hi, through: 8, by: -1) {
            for i in 0...(chars.count - n) {
                let s = String(chars[i..<(i + n)])
                if let v = bitext[s] { return v }
            }
        }
        return nil
    }

    func translate(_ text: String) -> String { translateWithMatch(text).0 }

    /// 与语料库一致的分句粒度：只按句末标点切，保留标点
    private func coarseSplit(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for ch in text {
            cur.append(ch)
            if "。！？；".contains(ch) {
                let t = cur.trimmed
                if t.count > 1 { out.append(t) }
                cur = ""
            }
        }
        if cur.trimmed.count > 1 { out.append(cur.trimmed) }
        return out.isEmpty ? [text] : out
    }

    private func split(_ text: String) -> [String] {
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

    /// 文言常用词 / 短语 → 现代汉语（长词优先，扫描替换，不做链式二次替换）
    private static let wordMap: [(String, String)] = [
        ("不亦……乎", "不也是……吗"), ("不亦…乎", "不也是…吗"), ("无乃…乎", "恐怕…吧"),
        ("得无…乎", "莫非…吧"), ("何以…为", "为什么要…呢"), ("奈…何", "拿…怎么办"),
        ("为…所", "被…所"), ("孰与", "与…相比哪一个更"), ("是以", "因此"), ("是故", "因此"),
        ("然则", "既然如此，那么"), ("虽然", "即使这样"), ("于是", "在这时"), ("所以", "…的缘故"),
        ("然后", "这样以后"), ("然而", "但是"), ("而已", "罢了"), ("云尔", "罢了"),
        ("吾", "我"), ("予", "我"), ("余", "我"), ("朕", "我"), ("孤", "我"), ("寡人", "我"),
        ("尔", "你"), ("汝", "你"), ("女", "你"), ("若", "你"), ("乃", "于是"), ("其", "他（它）的"),
        ("之", "它"), ("者", "……的人"), ("所", "……的"), ("夫", "说到那"), ("盖", "大概"),
        ("曰", "说"), ("云", "说"), ("谓", "对……说"), ("故", "所以"), ("则", "就"),
        ("遂", "于是"), ("乃", "于是"), ("而", "并且"), ("以", "用"), ("于", "在"),
        ("乎", "吗"), ("哉", "啊"), ("矣", "了"), ("焉", "在那里"), ("耳", "罢了"),
        ("弗", "不"), ("勿", "不要"), ("未", "没有"), ("莫", "没有谁"), ("皆", "都"),
        ("悉", "全都"), ("咸", "都"), ("甚", "很"), ("益", "更加"), ("亟", "急忙"),
        ("尝", "曾经"), ("既", "已经"), ("方", "正"), ("会", "恰逢"), ("及", "等到"),
        ("虽", "即使"), ("苟", "如果"), ("使", "假如"), ("岂", "难道"), ("安", "怎么"),
        ("曷", "为什么"), ("胡", "为什么"), ("惟", "只"), ("唯", "只"), ("斯", "这"),
        ("是", "这"), ("此", "这"), ("彼", "那"), ("何", "什么"), ("奚", "什么"),
        ("或", "有人"), ("众", "众人"), ("君子", "有德行的人"), ("小人", "普通人"),
        ("圣人", "圣明的人"), ("天下", "天下人"), ("百姓", "百姓"), ("诸侯", "各国君主"),
        ("可以", "可以凭借"), ("以为", "认为"), ("至于", "以至于"), ("于是乎", "于是"),
        ("不亦", "不也是"), ("奈何", "怎么办"), ("几何", "多少"), ("庶几", "差不多"),
        ("敢", "冒昧地"), ("请", "请允许我"), ("谨", "恭敬地"), ("窃", "私下"),
        ("愿", "希望"), ("闻", "听说"), ("见", "看见"), ("知", "懂得"), ("行", "实行"),
        ("道", "说"), ("居", "处在"), ("处", "处于"), ("去", "离开"), ("返", "返回"),
        ("亡", "丢失"), ("得", "得到"), ("失", "失去"), ("生", "产生"), ("死", "死亡"),
        ("始", "开始"), ("终", "最终"), ("卒", "终于"), ("竟", "最终"), ("复", "又"),
        ("亦", "也"), ("又", "又"), ("且", "况且"), ("况", "何况"), ("但", "只"),
        ("独", "独自"), ("俱", "一起"), ("并", "一起"), ("相", "互相"), ("自", "自己"),
        ("从", "跟随"), ("至", "到"), ("往", "去"), ("来", "来"), ("归", "回来"),
        ("曰若", "说到"), ("嗟夫", "唉"), ("呜呼", "唉"), ("噫", "唉"), ("嘻", "唉")
    ]
}

/// 文言句式 + 虚词扫描替换，输出可读的本机意译
enum GuwenRules {
    static func render(_ sentence: String) -> String {
        var s = sentence
        // 判断句「……者，……也」→「……就是……」
        if s.contains("者"), s.hasSuffix("也") || s.hasSuffix("也。") {
            s = s.replacingOccurrences(of: "者，", with: "，就是")
                 .replacingOccurrences(of: "者", with: "，就是")
            s = s.replacingOccurrences(of: "也。", with: "。").replacingOccurrences(of: "也", with: "")
        }
        // 反问「不亦…乎」
        if s.contains("不亦"), s.contains("乎") {
            s = s.replacingOccurrences(of: "不亦", with: "不也是")
                 .replacingOccurrences(of: "乎", with: "吗")
        }
        // 被动「为…所…」
        if s.contains("为"), s.contains("所") {
            s = s.replacingOccurrences(of: "为", with: "被")
        }
        // 其余虚词按最长匹配扫描替换（替换文本不再参与后续匹配）
        let rules = LocalTranslationEngine.shared.rules
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            var hit: (String, String)? = nil
            for (k, v) in rules {
                if let end = s.index(i, offsetBy: k.count, limitedBy: s.endIndex),
                   String(s[i..<end]) == k { hit = (k, v); break }
            }
            if let (k, v) = hit {
                out += v
                i = s.index(i, offsetBy: k.count)
            } else {
                out.append(s[i])
                i = s.index(after: i)
            }
        }
        var t = out.trimmed
        if t.isEmpty { t = sentence.trimmed }
        return t
    }
}
