import Foundation

/// 古文预处理：断句 + 多音字/通假字处理 + 上下文情感与停顿控制
enum GuwenPreprocessor {
    /// (原字, 通假/多音目标, 说明)
    private static let tongjia: [(String, String, String)] = [
        ("说", "悦", "「说」通「悦」，读 yuè，意为高兴"),
        ("女", "汝", "「女」通「汝」，读 rǔ，意为你"),
        ("知", "智", "「知」通「智」，读 zhì，意为智慧"),
        ("亡", "无", "「亡」通「无」，读 wú，意为没有"),
        ("见", "现", "「见」通「现」，读 xiàn，意为出现"),
        ("反", "返", "「反」通「返」，读 fǎn，意为返回"),
        ("惠", "慧", "「惠」通「慧」，意为聪慧"),
        ("徧", "遍", "「徧」通「遍」，意为普遍"),
        ("属", "嘱", "「属」通「嘱」，读 zhǔ，意为嘱托"),
        ("曾", "增", "「曾」通「增」，意为增加"),
        ("拂", "弼", "「拂」通「弼」，读 bì，意为辅佐"),
        ("衡", "横", "「衡」通「横」，意为梗塞"),
        ("辩", "辨", "「辩」通「辨」，意为辨别"),
        ("帖", "贴", "「帖」通「贴」"),
        ("火", "伙", "「火」通「伙」"),
        ("邪", "耶", "「邪」通「耶」，读 yé，语气词"),
        ("不", "否", "「不」通「否」，读 fǒu，用于问句"),
        ("坐", "座", "「坐」通「座」"),
        ("直", "值", "「直」通「值」"),
        ("食", "饲", "「食」通「饲」，读 sì，意为喂养"),
        ("罢", "疲", "「罢」通「疲」")
    ]

    /// 给翻译模型的预处理提示（不改变原文显示）
    static func hint(for text: String) -> String {
        var notes: [String] = []
        for (a, b, note) in tongjia where text.contains(a) && notes.count < 3 { notes.append(note) }
        if notes.isEmpty { return "预处理提示：按文言句式断句翻译，注意古今异义。" }
        return "预处理提示（通假字/多音字）：" + notes.joined(separator: "；") + "。"
    }

    /// 朗读专用文本：把易读错的多音字替换为同音常用字，仅用于合成，不改变显示
    static func speechText(for text: String) -> String {
        var out = text
        for (a, b, _) in tongjia {
            // 只在明显语境中替换，避免误伤常见字
            if ["说", "女", "知", "亡", "见", "反", "属", "邪", "不", "食"].contains(a) {
                if a == "说", text.contains("不亦说乎") { out = out.replacingOccurrences(of: "不亦说乎", with: "不亦悦乎") }
                if a == "女", text.contains("诲女") { out = out.replacingOccurrences(of: "诲女", with: "诲汝") }
                if a == "知", text.contains("知者") { out = out.replacingOccurrences(of: "知者", with: "智者") }
            } else { out = out.replacingOccurrences(of: a, with: b) }
        }
        return out
    }

    /// 断句：对缺少标点的古文按语气词与虚词补标点，并规范全角标点
    static func punctuate(_ text: String) -> String {
        var t = text
            .replacingOccurrences(of: ",", with: "，")
            .replacingOccurrences(of: "?", with: "？")
            .replacingOccurrences(of: "!", with: "！")
            .replacingOccurrences(of: ";", with: "；")
            .replacingOccurrences(of: ":", with: "：")
        let hasPunctuation = t.contains("，") || t.contains("。") || t.contains("？") || t.contains("！")
        if !hasPunctuation, t.count > 12 {
            var out = ""
            for (i, ch) in t.enumerated() {
                out.append(ch)
                if "乎哉矣也焉耳".contains(ch), i < t.count - 1 { out.append(i % 3 == 0 ? "，" : "。") }
                else if i > 0, i % 12 == 0 { out.append("，") }
            }
            if !out.hasSuffix("。") && !out.hasSuffix("？") && !out.hasSuffix("！") { out.append("。") }
            t = out
        }
        return t
    }

    /// 情感判定：结合上下文关键词、语气词与标点密度
    static func emotion(text: String, context: String = "") -> Emotion {
        let s = text + context
        let sad = ["悲", "哀", "泣", "痛", "哭", "亡", "殁", "孤", "寒", "愁", "忧", "谪", "萧然", "冥冥", "虎啸猿啼", "去国怀乡", "感极而悲", "呜呼", "噫"]
        let heroic = ["壮", "豪", "破", "斩", "驰", "千里", "万顷", "衔远山", "吞长江", "浩浩汤汤", "先天下", "气", "怒号", "排空", "激", "奋", "战", "破阵"]
        let calm = ["悠然", "闲", "静", "徐", "清", "山水", "春风", "明月", "青青", "翔集", "游泳", "渔歌", "乐", "悦"]
        var score = (sad: 0, heroic: 0, calm: 0)
        for k in sad where s.contains(k) { score.sad += 1 }
        for k in heroic where s.contains(k) { score.heroic += 1 }
        for k in calm where s.contains(k) { score.calm += 1 }
        let exclaim = s.filter { "！？".contains($0) }.count
        if score.sad >= 3 || (score.sad >= 2 && exclaim >= 1) { return .tragic }
        if score.heroic >= 3 || (score.heroic >= 2 && exclaim >= 2) { return .inspired }
        if score.sad >= 1 && score.sad >= score.calm { return .gloomy }
        if score.calm >= 2 { return .calm }
        return .neutral
    }

    /// 生成带情感、停顿、重音与语调的 SSML（Edge 神经语音）
    static func ssml(text: String, emotion: Emotion, rate: Double, voice: String, pitch: Double = 1.0) -> String {
        let speak = speechText(for: punctuate(text))
        let ratePct = Int((rate - 1.0) * 100)
        let baseRate = ratePct >= 0 ? "+\(ratePct)%" : "\(ratePct)%"
        let emotionRate = combine(baseRate, emotion.rateBoost)
        let emotionPitch = Int(emotion.pitch.replacingOccurrences(of: "%", with: "")) ?? 0
        let totalPitch = emotionPitch + Int((pitch - 1.0) * 100)
        let finalPitch = totalPitch >= 0 ? "+\(totalPitch)%" : "\(totalPitch)%"
        // 只使用该音色确定支持的 express-as 风格；方言音色省略该标签，避免服务端拒绝合成
        let style = EdgeVoices.style(for: voice, emotion: emotion)
        let degree = emotion == .tragic ? "1.5" : (emotion == .inspired ? "1.4" : "1.2")
        let escaped = ssmlEscape(speak)
        let sentences = splitSentences(escaped)
        var body = ""
        for (i, sentence) in sentences.enumerated() {
            let pause = emotion == .tragic ? 520 : (emotion == .gloomy ? 420 : (emotion == .inspired ? 220 : 320))
            let core = (emotion == .inspired || emotion == .tragic) && i == 0
                ? "<emphasis level=\"moderate\">\(sentence)</emphasis>" : sentence
            let prosody = "<prosody pitch=\"\(finalPitch)\" rate=\"\(emotionRate)\">\(core)</prosody>"
            let wrapped = style.map { "<mstts:express-as style=\"\($0)\" styledegree=\"\(degree)\">\(prosody)</mstts:express-as>" } ?? prosody
            body += wrapped + "<break time=\"\(pause)ms\"/>"
        }
        return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xmlns:mstts='https://www.w3.org/2001/mstts' xml:lang='zh-CN'><voice name='\(voice)'>\(body)</voice></speak>"
    }

    private static func combine(_ a: String, _ b: String) -> String {
        let x = Int(a.replacingOccurrences(of: "%", with: "")) ?? 0
        let y = Int(b.replacingOccurrences(of: "%", with: "")) ?? 0
        let v = x + y
        return v >= 0 ? "+\(v)%" : "\(v)%"
    }

    private static func splitSentences(_ s: String) -> [String] {
        var out: [String] = []
        var buf = ""
        for ch in s {
            buf.append(ch)
            if "。！？；".contains(ch) { if !buf.trimmed.isEmpty { out.append(buf) }; buf = "" }
        }
        if !buf.trimmed.isEmpty { out.append(buf) }
        return out.isEmpty ? [s] : out
    }

    static func ssmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "'", with: "&apos;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
