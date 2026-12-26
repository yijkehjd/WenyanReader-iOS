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

/// 默认免费引擎：多个匿名免 Key 通道自动兜底（超时 / 限流重试 / 失败降级）
final class FreeTranslationEngine: TranslationEngine {
    let name = "免费匿名通道（Kilo / Pollinations）"

    private final class Channel {
        let name: String
        let send: (String, String, @escaping (String?) -> Void) -> Void
        init(_ name: String, _ send: @escaping (String, String, @escaping (String?) -> Void) -> Void) {
            self.name = name; self.send = send
        }
    }

    private var channels: [Channel] = []
    private init() {
        // 1) Kilo Gateway 匿名免费模型（每 IP 每小时约 200 次，无需 Key）
        channels.append(Channel("Kilo Gateway") { prompt, system, done in
            HTTPClient.postJSON("https://ai-gateway.kilo.ai/api/v1/chat/completions",
                                body: chatBody("nvidia/nemotron-3.5-lightning:free", system, prompt),
                                timeout: 14) { d, r in
                guard let r = r, (200...299).contains(r.statusCode) else { done(nil); return }
                done(chatContent(d))
            }
        })
        // 2) Pollinations Classic OpenAI 兼容（免注册）
        channels.append(Channel("Pollinations OpenAI") { prompt, system, done in
            HTTPClient.postJSON("https://text.pollinations.ai/openai",
                                body: chatBody("openai-fast", system, prompt), timeout: 14) { d, r in
                guard let r = r, (200...299).contains(r.statusCode) else { done(nil); return }
                done(chatContent(d))
            }
        })
        // 3) Pollinations Classic GET 文本通道
        channels.append(Channel("Pollinations Classic") { prompt, system, done in
            let p = (system + "\n" + prompt).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? prompt
            HTTPClient.text("https://text.pollinations.ai/\(p)", timeout: 14) { s in
                guard let s = s, !s.contains("Payment Required"), !s.trimmed.isEmpty else { done(nil); return }
                done(TranslationEngines.clean(s))
            }
        })
    }

    static let shared = FreeTranslationEngine()

    func translate(text: String, context: String, completion: @escaping (String?) -> Void) {
        let prompt = TranslationEngines.prompt(text: text, context: context)
        let system = TranslationEngines.systemPrompt
        attempt(index: 0, retry: 0, prompt: prompt, system: system, completion: completion)
    }

    private func attempt(index: Int, retry: Int, prompt: String, system: String,
                         completion: @escaping (String?) -> Void) {
        guard index < channels.count else { completion(nil); return }
        let c = channels[index]
        c.send(prompt, system) { [weak self] result in
            if let r = result, r.trimmed.nonEmpty { completion(r); return }
            // 限流 / 5xx 时短退避重试一次，再切换到下一通道
            if retry == 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.8) {
                    self?.attempt(index: index, retry: 1, prompt: prompt, system: system, completion: completion)
                }
            } else {
                self?.attempt(index: index + 1, retry: 0, prompt: prompt, system: system, completion: completion)
            }
        }
    }
}

/// 用户自填 Key 的 OpenAI 兼容大模型翻译引擎（无需重新编译即可切换）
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
                            headers: ["Authorization": "Bearer \(s.translationKey)"], timeout: 25) { d, r in
            guard let r = r, (200...299).contains(r.statusCode) else { completion(nil); return }
            completion(chatContent(d))
        }
    }
}

/// 本地规则兜底：完全离线时也给出可读的现代汉语意译
enum LocalFallbackTranslation {
    private static let map: [(String, String)] = [
        ("不亦…乎", "不也是…吗"), ("是以", "因此"), ("所以", "…的原因"), ("然后", "这样以后"),
        ("吾", "我"), ("予", "我"), ("余", "我"), ("尔", "你"), ("汝", "你"), ("女", "你"),
        ("其", "他（它）的"), ("之", "它"), ("者", "……的人"), ("所", "……的"),
        ("曰", "说"), ("云", "说"), ("谓", "对……说"), ("故", "所以"), ("盖", "大概"),
        ("则", "就"), ("乃", "于是"), ("遂", "于是"), ("而", "并且"), ("以", "用"),
        ("于", "在"), ("乎", "吗"), ("哉", "啊"), ("矣", "了"), ("也", ""), ("焉", "在那里"),
        ("弗", "不"), ("勿", "不要"), ("未", "没有"), ("莫", "没有谁"), ("皆", "都"),
        ("悉", "全都"), ("咸", "都"), ("甚", "很"), ("益", "更加"), ("亟", "急忙"),
        ("尝", "曾经"), ("既", "已经"), ("方", "正"), ("会", "恰逢"), ("及", "等到"),
        ("虽", "即使"), ("然", "然而"), ("若", "如果"), ("苟", "如果"), ("使", "假如"),
        ("岂", "难道"), ("安", "怎么"), ("曷", "为什么"), ("胡", "为什么"),
        ("夫", "说到那"), ("盖", "原来是"), ("惟", "只"), ("唯", "只"), ("斯", "这"),
        ("是", "这"), ("此", "这"), ("彼", "那"), ("何", "什么"), ("奚", "什么")
    ]

    static func translate(_ text: String) -> String {
        var out = text
        for (k, v) in map { out = out.replacingOccurrences(of: k, with: v) }
        out = out.replacingOccurrences(of: "，", with: "，").replacingOccurrences(of: "。", with: "。")
        return "（离线兜底·规则意译）" + out.trimmed
    }
}

/// 翻译调度：缓存命中不请求、串行限流、同段只请求一次、失败降级
final class TranslationService {
    static let shared = TranslationService()
    private let queue = DispatchQueue(label: "wenyan.translation")
    private var last: TimeInterval = 0
    private var inflight: Set<String> = []
    private let lock = NSLock()

    private var engine: TranslationEngine {
        AppSettings.shared.translationMode == "custom" && AppSettings.shared.customTranslationReady
            ? CustomTranslationEngine.shared : FreeTranslationEngine.shared
    }

    func translate(paragraph: Paragraph, context: String, completion: @escaping (String, Bool) -> Void) {
        let store = LibraryStore.shared
        if let cached = store.cachedTranslation(paragraph.id) {
            DispatchQueue.main.async { completion(cached.text, true) }
            return
        }
        lock.lock()
        if inflight.contains(paragraph.id) { lock.unlock(); return }
        inflight.insert(paragraph.id)
        lock.unlock()

        queue.async {
            // 限流：两次远程请求之间至少间隔 0.8 秒
            let now = Date().timeIntervalSince1970
            let wait = max(0, 0.8 - (now - self.last))
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            self.last = Date().timeIntervalSince1970

            let group = DispatchGroup()
            group.enter()
            var result: String?
            self.engine.translate(text: paragraph.text, context: context) { r in result = r; group.leave() }
            let timeout = group.wait(timeout: .now() + 30)
            if timeout == .timedOut { result = nil }

            let engineName = self.engine.name
            self.lock.lock(); self.inflight.remove(paragraph.id); self.lock.unlock()
            let finalText: String
            let cachedOK: Bool
            if let r = result, r.trimmed.nonEmpty {
                finalText = r
                store.cacheTranslation(r, pid: paragraph.id, bookId: paragraph.bookId, engine: engineName)
                cachedOK = true
            } else {
                finalText = LocalFallbackTranslation.translate(paragraph.text)
                cachedOK = false   // 兜底不写入缓存，网络恢复后可重试
            }
            DispatchQueue.main.async { completion(finalText, cachedOK) }
        }
    }
}
