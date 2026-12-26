import Foundation

protocol TranslationEngine {
    var name: String { get }
    func translate(text: String, context: String, completion: @escaping (String?) -> Void)
}

private func chatContent(_ data: Data?) -> String? {
    guard let d = data,
          let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let choices = obj["choices"] as? [[String: Any]],
          let msg = choices.first?["message"] as? [String: Any],
          let content = msg["content"] as? String else { return nil }
    return TranslationEngines.clean(content)
}

private func chatBody(_ model: String, _ system: String, _ user: String) -> [String: Any] {
    ["model": model, "temperature": 0.2, "max_tokens": 700,
     "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
}

enum TranslationEngines {
    static let systemPrompt = "你是文言文翻译专家。把用户给出的文言文段落逐句翻译成通顺、准确的现代汉语；保留人名、地名、官职与典故；处理通假字、多音字与古今异义；只输出译文本身，不要解释、不要加标题、引号或 Markdown。"

    static func clean(_ s: String) -> String {
        var t = s.trimmed
        t = t.replacingOccurrences(of: "```", with: "")
        for prefix in ["译文：", "译文:", "翻译：", "翻译:", "现代汉语：", "现代汉语:"] {
            if t.hasPrefix(prefix) { t = String(t.dropFirst(prefix.count)).trimmed }
        }
        if t.count >= 2, (t.first == "\"" && t.last == "\"") || (t.first == "“" && t.last == "”") {
            t = String(t.dropFirst().dropLast()).trimmed
        }
        return t.components(separatedBy: .newlines).filter { !$0.trimmed.isEmpty }.joined(separator: "\n")
    }

    static func prompt(text: String, context: String) -> String {
        let hint = GuwenPreprocessor.hint(for: text)
        return "上下文：\(context.isEmpty ? "（无）" : context)\n原文：\(text)\n\(hint)"
    }

    /// 在线结果质量门禁：小模型常出现「照抄原文 / 加解释 / 拒答 / 文白混杂」，
    /// 不合格一律丢弃并保留权威语料或本机译文，避免越翻越不准。
    static func acceptable(_ result: String, source: String) -> Bool {
        let t = clean(result)
        let s = source.trimmed
        guard t.count >= 2, s.count >= 2, t != s else { return false }
        for p in ["译文：", "译文:", "翻译：", "翻译:", "以下是", "作为", "抱歉", "对不起",
                  "我无法", "无法翻译", "注：", "解释：", "原文：", "I'm sorry", "Sorry", "AI"] {
            if t.hasPrefix(p) { return false }
        }
        if t.contains("```") || t.contains("**") || t.contains("###") || t.contains("http") { return false }
        var han = 0
        var archaic = 0
        for u in t.unicodeScalars {
            let v = u.value
            if (v >= 0x3400 && v <= 0x9FFF) || (v >= 0xF900 && v <= 0xFAFF) { han += 1 }
            if let scalar = UnicodeScalar(v), "之乎者也矣焉哉其曰于则以而".contains(Character(scalar)) { archaic += 1 }
        }
        guard han >= 2, Double(han) / Double(t.count) >= 0.5 else { return false }
        // 现代译文里文言虚词密度不应过高，否则多半是照抄或半文半白
        guard Double(archaic) / Double(max(1, han)) < 0.14 else { return false }
        guard t.count >= max(2, Int(Double(s.count) * 0.4)), t.count <= max(20, s.count * 5) else { return false }
        return true
    }
}

/// 免费在线精译通道：并行发起、任一通过质量门禁即返回、整体 9 秒硬上限。
/// 匿名接口有按 IP 限流（402/429），命中后冷却 70 秒快速退避，期间静默保留本机译文。
final class FreeTranslationEngine: TranslationEngine {
    let name = "在线精译"

    private final class Channel {
        let name: String
        let send: (String, String, @escaping (String?) -> Void) -> Void
        init(_ name: String, _ send: @escaping (String, String, @escaping (String?) -> Void) -> Void) {
            self.name = name; self.send = send
        }
    }
    private var channels: [Channel] = []
    private let lock = NSLock()
    private var cooldownUntil: TimeInterval = 0

    private var available: Bool {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince1970 >= cooldownUntil
    }
    /// 匿名接口按 IP 限流：402/429 后冷却 70 秒，避免连珠炮式请求
    private func noteLimited() {
        lock.lock(); cooldownUntil = Date().timeIntervalSince1970 + 70; lock.unlock()
    }
    /// 把状态码回传给冷却判定
    private func withLimitAwareness(_ r: (HTTPURLResponse?)) {
        if let r = r, r.statusCode == 402 || r.statusCode == 429 || r.statusCode == 403 { noteLimited() }
    }

    private init() {
        channels.append(Channel("Pollinations OpenAI") { prompt, system, done in
            HTTPClient.postJSON("https://text.pollinations.ai/openai",
                                body: chatBody("openai-fast", system, prompt),
                                headers: ["Referer": "https://wenyanreader.app"], timeout: 9) { d, r in
                guard let d = d, let r = r, (200...299).contains(r.statusCode) else {
                    self.withLimitAwareness(r); done(nil); return
                }
                done(chatContent(d))
            }
        })
        channels.append(Channel("Kilo Gateway") { prompt, system, done in
            HTTPClient.postJSON("https://ai-gateway.kilo.ai/api/v1/chat/completions",
                                body: chatBody("nvidia/nemotron-3.5-lightning:free", system, prompt), timeout: 8) { d, r in
                guard let d = d, let r = r, (200...299).contains(r.statusCode) else {
                    self.withLimitAwareness(r); done(nil); return
                }
                done(chatContent(d))
            }
        })
    }
    static let shared = FreeTranslationEngine()

    func translate(text: String, context: String, completion: @escaping (String?) -> Void) {
        guard available else { completion(nil); return }
        let prompt = TranslationEngines.prompt(text: text, context: context)
        let system = TranslationEngines.systemPrompt
        let lock = NSLock()
        var finished = false
        var remaining = channels.count
        func finish(_ r: String?) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true; lock.unlock()
            completion(r)
        }
        for c in channels {
            c.send(prompt, system) { r in
                if let r = r, TranslationEngines.acceptable(r, source: text) {
                    finish(TranslationEngines.clean(r)); return
                }
                lock.lock(); remaining -= 1; let last = remaining <= 0; lock.unlock()
                if last { finish(nil) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 9) { finish(nil) }
    }
}

/// 用户自填 Key 的 OpenAI 兼容大模型翻译引擎（高质量精译）
final class CustomTranslationEngine: TranslationEngine {
    var name: String { "自定义模型（\(AppSettings.shared.translationModel)）" }
    static let shared = CustomTranslationEngine()

    func translate(text: String, context: String, completion: @escaping (String?) -> Void) {
        let s = AppSettings.shared
        guard s.customTranslationReady else { completion(nil); return }
        var base = s.translationBaseURL.trimmed
        if base.hasSuffix("/") { base = String(base.dropLast()) }
        let url = base.hasSuffix("/chat/completions") ? base : base + "/chat/completions"
        HTTPClient.postJSON(url, body: chatBody(s.translationModel, TranslationEngines.systemPrompt,
                                                TranslationEngines.prompt(text: text, context: context)),
                            headers: ["Authorization": "Bearer \(s.translationKey)"], timeout: 20) { d, r in
            guard let r = r, (200...299).contains(r.statusCode) else { completion(nil); return }
            completion(chatContent(d))
        }
    }
}

/// 兼容旧调用点的本机兜底别名（现在使用内置对照库 + 扩展语料 + 规则意译）
enum LocalFallbackTranslation {
    static func translate(_ text: String) -> String {
        LocalTranslationEngine.shared.translate(text)
    }
}

/// 翻译调度：权威语料即时返回（永不等待），在线精译仅在语料未命中时异步增强并写入缓存。
final class TranslationService {
    static let shared = TranslationService()
    private let queue = DispatchQueue(label: "wenyan.translation", attributes: .concurrent)
    private let lock = NSLock()
    private var inflight: Set<String> = []

    /// corpus（默认）= 权威语料优先，未命中段落用免费在线大模型异步精译增强；
    /// offline = 仅本机语料与规则，完全离线；custom = 用户自填 Key 的高质量精译。
    private var engine: TranslationEngine? {
        let s = AppSettings.shared
        if s.translationMode == "custom" && s.customTranslationReady { return CustomTranslationEngine.shared }
        if s.translationMode == "corpus", s.onlineEnhance { return FreeTranslationEngine.shared }
        return nil
    }

    /// completion 的 Bool 表示是否为「在线精译」结果（false = 语料/本机译文）
    func translate(paragraph: Paragraph, context: String, completion: @escaping (String, Bool) -> Void) {
        let store = LibraryStore.shared
        if let cached = store.cachedTranslation(paragraph.id),
           !cached.engine.contains("在线匿名") {   // 旧版乱译缓存不再信任
            let online = !cached.engine.hasPrefix("local")
            DispatchQueue.main.async { completion(cached.text, online) }
            return
        }

        // 1) 立即给出本机译文：内置对照库 → 按需扩展平行语料 → 文言句式规则
        let (local, matched) = LocalTranslationEngine.shared.translateWithMatch(paragraph.text)
        let localText = local.trimmed.nonEmpty ? local : paragraph.text
        DispatchQueue.main.async { completion(localText, false) }

        // 2) 权威语料已完整覆盖的段落不再交给模型改写，避免把准确译文改坏
        if matched { return }
        guard let engine = engine else { return }

        // 3) 同段只允许一个在线请求；失败或质量不合格静默，保留本机译文
        lock.lock()
        if inflight.contains(paragraph.id) { lock.unlock(); return }
        inflight.insert(paragraph.id)
        lock.unlock()

        let engineName = engine.name
        queue.async {
            let group = DispatchGroup()
            group.enter()
            var result: String?
            engine.translate(text: paragraph.text, context: context) { r in result = r; group.leave() }
            _ = group.wait(timeout: .now() + 12)
            self.lock.lock(); self.inflight.remove(paragraph.id); self.lock.unlock()
            guard let r = result, TranslationEngines.acceptable(r, source: paragraph.text) else { return }
            let text = TranslationEngines.clean(r)
            store.cacheTranslation(text, pid: paragraph.id, bookId: paragraph.bookId, engine: engineName)
            DispatchQueue.main.async { completion(text, true) }
        }
    }

    /// 清除本机译文缓存写入的旧兜底记录，便于重新精译
    func forget(_ pid: String) {
        lock.lock(); inflight.remove(pid); lock.unlock()
    }
}
