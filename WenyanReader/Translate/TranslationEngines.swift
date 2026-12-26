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
    ["model": model, "temperature": 0.3, "max_tokens": 700,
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
}

/// 在线免费通道：并行发起、任一成功即返回、整体 9 秒硬上限。
/// 用于「本机译文之后的异步精译增强」，失败完全不影响阅读。
final class FreeTranslationEngine: TranslationEngine {
    let name = "在线匿名通道（Kilo / Pollinations）"

    private final class Channel {
        let name: String
        let send: (String, String, @escaping (String?) -> Void) -> Void
        init(_ name: String, _ send: @escaping (String, String, @escaping (String?) -> Void) -> Void) {
            self.name = name; self.send = send
        }
    }
    private var channels: [Channel] = []

    private init() {
        channels.append(Channel("Kilo Gateway") { prompt, system, done in
            HTTPClient.postJSON("https://ai-gateway.kilo.ai/api/v1/chat/completions",
                                body: chatBody("nvidia/nemotron-3.5-lightning:free", system, prompt),
                                timeout: 7) { d, r in
                guard let r = r, (200...299).contains(r.statusCode) else { done(nil); return }
                done(chatContent(d))
            }
        })
        channels.append(Channel("Pollinations OpenAI") { prompt, system, done in
            HTTPClient.postJSON("https://text.pollinations.ai/openai",
                                body: chatBody("openai-fast", system, prompt), timeout: 7) { d, r in
                guard let r = r, (200...299).contains(r.statusCode) else { done(nil); return }
                done(chatContent(d))
            }
        })
        channels.append(Channel("Pollinations Classic") { prompt, system, done in
            let p = (system + "\n" + prompt).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? prompt
            HTTPClient.text("https://text.pollinations.ai/\(p)", timeout: 7) { s in
                guard let s = s, !s.contains("Payment Required"), !s.trimmed.isEmpty else { done(nil); return }
                done(TranslationEngines.clean(s))
            }
        })
    }
    static let shared = FreeTranslationEngine()

    func translate(text: String, context: String, completion: @escaping (String?) -> Void) {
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
                if let r = r, r.trimmed.nonEmpty { finish(r); return }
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

/// 兼容旧调用点的本机兜底别名（现在使用内置对照库 + 规则意译）
enum LocalFallbackTranslation {
    static func translate(_ text: String) -> String {
        LocalTranslationEngine.shared.translate(text)
    }
}

/// 翻译调度：本机译文即时返回（永不等待），在线精译异步增强并写入缓存。
final class TranslationService {
    static let shared = TranslationService()
    private let queue = DispatchQueue(label: "wenyan.translation", attributes: .concurrent)
    private let lock = NSLock()
    private var inflight: Set<String> = []

    private var engine: TranslationEngine {
        AppSettings.shared.translationMode == "custom" && AppSettings.shared.customTranslationReady
            ? CustomTranslationEngine.shared : FreeTranslationEngine.shared
    }

    /// completion 的 Bool 表示是否为「在线精译」结果（false = 本机译文 / 本机缓存）
    func translate(paragraph: Paragraph, context: String, completion: @escaping (String, Bool) -> Void) {
        let store = LibraryStore.shared
        if let cached = store.cachedTranslation(paragraph.id) {
            let online = !cached.engine.hasPrefix("local")
            DispatchQueue.main.async { completion(cached.text, online) }
            return
        }

        // 1) 立即给出本机译文，UI 不再出现长时间「正在翻译」
        let local = LocalTranslationEngine.shared.translate(paragraph.text)
        let localText = local.trimmed.nonEmpty ? local : paragraph.text
        DispatchQueue.main.async { completion(localText, false) }

        // 2) 同段只允许一个在线请求；失败静默，保留本机译文
        lock.lock()
        if inflight.contains(paragraph.id) { lock.unlock(); return }
        inflight.insert(paragraph.id)
        lock.unlock()

        let engine = self.engine
        let engineName = engine.name
        queue.async {
            let group = DispatchGroup()
            group.enter()
            var result: String?
            engine.translate(text: paragraph.text, context: context) { r in result = r; group.leave() }
            _ = group.wait(timeout: .now() + 12)
            self.lock.lock(); self.inflight.remove(paragraph.id); self.lock.unlock()
            guard let r = result, r.trimmed.nonEmpty else { return }
            store.cacheTranslation(r, pid: paragraph.id, bookId: paragraph.bookId, engine: engineName)
            DispatchQueue.main.async { completion(r, true) }
        }
    }

    /// 清除本机译文缓存写入的旧兜底记录，便于重新精译
    func forget(_ pid: String) {
        lock.lock(); inflight.remove(pid); lock.unlock()
    }
}
