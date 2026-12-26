import Foundation

/// 声明式规则子集执行器。
/// 仅支持：CSS 选择器子集 / XPath 子集 / JSONPath 子集 / 正则替换。
/// 不执行任何脚本；含脚本标记的书源在解析阶段即被过滤。
enum RuleSafety {
    private static let markers = ["<js>", "@js:", "@js", "javaScript", "javascriptEnabled",
                                  "eval(", "new Function", "require(", "importScripts", "<script"]
    static func containsScript(_ text: String) -> Bool {
        let lower = text.lowercased()
        for m in markers where lower.contains(m.lowercased()) { return true }
        return false
    }
}

struct HTMLNode {
    var tag: String = ""
    var attrs: [String: String] = [:]
    var text: String = ""
    var children: [HTMLNode] = []
    var isText: Bool = false
}

final class RuleEngine {
    static let shared = RuleEngine()
    private init() {}

    // MARK: - 极简 HTML DOM（足以支撑 CSS / XPath 子集）

    func parseHTML(_ html: String) -> HTMLNode {
        var root = HTMLNode(tag: "#root")
        var stack: [HTMLNode] = [root]
        let pattern = "<(/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return root }
        let ns = html as NSString
        var cursor = 0
        let matches = re.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        let voidTags: Set<String> = ["br", "img", "meta", "link", "hr", "input", "source", "area", "base", "col", "embed", "param", "wbr"]
        var skipping = 0
        for m in matches {
            let r = m.range
            if r.location > cursor {
                let chunk = ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
                let clean = Self.cleanEntities(chunk)
                if skipping == 0 && !clean.trimmed.isEmpty {
                    var n = HTMLNode(); n.isText = true; n.text = clean
                    stack[stack.count - 1].children.append(n)
                }
            }
            cursor = r.location + r.length
            let closing = ns.substring(with: m.range(at: 1)) == "/"
            let tag = ns.substring(with: m.range(at: 2)).lowercased()
            let attrStr = ns.substring(with: m.range(at: 3))
            if closing {
                if tag == "script" || tag == "style" { skipping = max(0, skipping - 1) }
                if stack.count > 1 {
                    let last = stack.removeLast()
                    stack[stack.count - 1].children.append(last)
                }
            } else {
                if tag == "script" || tag == "style" { skipping += 1 }
                var node = HTMLNode(tag: tag, attrs: Self.parseAttrs(attrStr))
                if voidTags.contains(tag) || attrStr.hasSuffix("/") {
                    stack[stack.count - 1].children.append(node)
                } else {
                    stack.append(node)
                }
            }
        }
        if cursor < ns.length {
            let chunk = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
            let clean = Self.cleanEntities(chunk)
            if !clean.trimmed.isEmpty { var n = HTMLNode(); n.isText = true; n.text = clean; stack[stack.count - 1].children.append(n) }
        }
        while stack.count > 1 {
            let last = stack.removeLast()
            stack[stack.count - 1].children.append(last)
        }
        return stack.first ?? root
    }

    private static func parseAttrs(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        let p = "([a-zA-Z_:][-a-zA-Z0-9_:.]*)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let re = try? NSRegularExpression(pattern: p, options: []) else { return out }
        let ns = s as NSString
        for m in re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            let v = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) :
                    (m.range(at: 4).location != NSNotFound ? ns.substring(with: m.range(at: 4)) : ns.substring(with: m.range(at: 5)))
            out[key] = v
        }
        return out
    }

    private static func cleanEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&nbsp;", with: " ")
         .replacingOccurrences(of: "&amp;", with: "&")
         .replacingOccurrences(of: "&lt;", with: "<")
         .replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&#39;", with: "'")
    }

    func text(of node: HTMLNode) -> String {
        var out = node.text
        for c in node.children { out += text(of: c) }
        return out
    }

    /// 提取 HTML 中的正文段落（EPUB XHTML / 网页正文通用）
    func extractParagraphs(_ html: String) -> [String] {
        let root = parseHTML(html)
        var paras: [String] = []
        collectParagraphs(root, &paras)
        let result = paras.map { $0.trimmed }.filter { !$0.isEmpty }
        if result.isEmpty { return [text(of: root).trimmed].filter { !$0.isEmpty } }
        return result
    }

    private func collectParagraphs(_ node: HTMLNode, _ out: inout [String]) {
        if ["p", "div", "li", "h1", "h2", "h3", "h4", "blockquote", "section"].contains(node.tag) {
            let t = text(of: node).trimmed
            if !t.isEmpty && t.count < 2000 {
                let childHasBlock = node.children.contains { ["p", "div", "li"].contains($0.tag) }
                if !childHasBlock { out.append(t); return }
            }
        }
        for c in node.children { collectParagraphs(c, &out) }
    }

    // MARK: - CSS 选择器子集

    private struct Compound {
        var tag: String?
        var classes: [String] = []
        var id: String?
        var attrs: [(String, String?)] = []
        var position: Int?           // :nth-child(n)
    }

    private func parseSelector(_ raw: String) -> ([Compound], String?) {
        var selector = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var attr: String?
        if let r = selector.range(of: "@", options: .backwards) {
            let tail = String(selector[r.upperBound...])
            if !tail.contains(" ") && !tail.contains("/") && !tail.isEmpty {
                attr = tail.lowercased(); selector = String(selector[..<r.lowerBound])
            }
        }
        if selector.hasSuffix("/text()") { attr = "text"; selector = String(selector.dropLast(7)) }
        if selector.hasPrefix("@css:") { selector = String(selector.dropFirst(5)) }
        if selector.hasPrefix("css:") { selector = String(selector.dropFirst(4)) }
        let parts = selector.split(whereSeparator: { $0 == " " || $0 == ">" }).map(String.init).filter { !$0.isEmpty && $0 != ">" }
        var compounds: [Compound] = []
        for p in parts {
            var c = Compound()
            var rest = p
            // 属性选择器
            if let re = try? NSRegularExpression(pattern: "\\[([a-zA-Z_:][-a-zA-Z0-9_:]*)(?:=[\"']?([^\"'\\]]*)[\"']?)?\\]", options: []) {
                let ns = rest as NSString
                let ms = re.matches(in: rest, options: [], range: NSRange(location: 0, length: ns.length))
                for m in ms.reversed() {
                    let k = ns.substring(with: m.range(at: 1)).lowercased()
                    let v = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
                    c.attrs.append((k, v))
                    rest = (rest as NSString).replacingCharacters(in: m.range, with: "")
                }
            }
            // :nth-child(n)
            if let re = try? NSRegularExpression(pattern: ":nth-child\\((\\d+)\\)", options: []) {
                let ns = rest as NSString
                if let m = re.firstMatch(in: rest, options: [], range: NSRange(location: 0, length: ns.length)) {
                    c.position = Int(ns.substring(with: m.range(at: 1)))
                    rest = (rest as NSString).replacingCharacters(in: m.range, with: "")
                }
            }
            // .class / #id / tag
            let tokens = rest.components(separatedBy: CharacterSet(charactersIn: ".#"))
            if let first = tokens.first, !first.isEmpty, first.first?.isLetter == true { c.tag = first.lowercased() }
            var idx = 0
            for ch in rest {
                if ch == "." || ch == "#" { idx += 1; continue }
            }
            let ns = rest as NSString
            if let re = try? NSRegularExpression(pattern: "([.#])([a-zA-Z0-9_-]+)", options: []) {
                for m in re.matches(in: rest, options: [], range: NSRange(location: 0, length: ns.length)) {
                    let mark = ns.substring(with: m.range(at: 1)), val = ns.substring(with: m.range(at: 2))
                    if mark == "." { c.classes.append(val) } else { c.id = val }
                }
            }
            _ = idx
            compounds.append(c)
        }
        return (compounds, attr)
    }

    private func matches(_ node: HTMLNode, _ c: Compound, index: Int) -> Bool {
        if node.isText { return false }
        if let t = c.tag, t != "*", node.tag != t { return false }
        if let id = c.id, node.attrs["id"] != id { return false }
        for cl in c.classes {
            let classes = (node.attrs["class"] ?? "").components(separatedBy: .whitespaces)
            if !classes.contains(cl) { return false }
        }
        for (k, v) in c.attrs {
            guard let actual = node.attrs[k] else { return false }
            if let v = v, actual != v, !actual.contains(v) { return false }
        }
        if let pos = c.position, index != pos - 1 { return false }
        return true
    }

    private func descendants(_ node: HTMLNode, tagOnly: Bool = false) -> [HTMLNode] {
        var out: [HTMLNode] = []
        for c in node.children { out.append(c); out.append(contentsOf: descendants(c)) }
        return out
    }

    func select(_ html: String, selector raw: String) -> [String] {
        let (compounds, attr) = parseSelector(raw)
        if compounds.isEmpty { return [] }
        let root = parseHTML(html)
        var current: [HTMLNode] = [root]
        for c in compounds {
            var next: [HTMLNode] = []
            for parent in current {
                let kids = parent.children
                for (i, kid) in kids.enumerated() where matches(kid, c, index: i) { next.append(kid) }
                if c.tag == nil && c.classes.isEmpty && c.id == nil && c.attrs.isEmpty { next.append(contentsOf: descendants(parent)) }
            }
            current = next.unique { "\($0.tag)|\($0.attrs.description)|\($0.text.prefix(40))" }
            if current.isEmpty { break }
        }
        return current.map { node -> String in
            let a = attr?.lowercased() ?? "text"
            if a == "text" || a == "text()" || a == "html" { return text(of: node).trimmed }
            if a == "outerhtml" || a == "html()" { return text(of: node).trimmed }
            return node.attrs[a] ?? ""
        }.filter { !$0.isEmpty }
    }

    /// 返回每个匹配节点的 HTML 片段，用于对列表项再套用子规则（Legado bookList 语义）
    func fragments(_ html: String, selector raw: String) -> [String] {
        let (compounds, _) = parseSelector(raw)
        if compounds.isEmpty { return [] }
        let root = parseHTML(html)
        var current: [HTMLNode] = [root]
        for c in compounds {
            var next: [HTMLNode] = []
            for parent in current {
                for (i, kid) in parent.children.enumerated() where matches(kid, c, index: i) { next.append(kid) }
                if c.tag == nil && c.classes.isEmpty && c.id == nil && c.attrs.isEmpty { next.append(contentsOf: descendants(parent)) }
            }
            current = next.unique { "\($0.tag)|\($0.attrs.description)|\($0.text.prefix(40))" }
        }
        return current.map { serialize($0) }
    }

    private func serialize(_ node: HTMLNode) -> String {
        if node.isText { return node.text }
        var attrs = ""
        for (k, v) in node.attrs { attrs += " \(k)=\"\(v)\"" }
        let body = node.text + node.children.map { serialize($0) }.joined()
        return "<\(node.tag)\(attrs)>\(body)</\(node.tag)>"
    }

    // MARK: - XPath 子集 → 转换为 CSS 选择器子集

    func xpath(_ html: String, expression: String) -> [String] {
        var expr = expression
        var attr: String?
        if expr.hasSuffix("/text()") { attr = "text"; expr = String(expr.dropLast(7)) }
        if expr.hasSuffix("/@href") { attr = "href"; expr = String(expr.dropLast(6)) }
        if expr.hasSuffix("/@src") { attr = "src"; expr = String(expr.dropLast(5)) }
        if let r = expr.range(of: "@", options: .backwards), expr.hasSuffix("]") == false {
            let tail = String(expr[r.upperBound...]).replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\"", with: "")
            if tail.allSatisfy({ $0.isLetter || $0 == "-" }) { attr = tail; expr = String(expr[..<r.lowerBound]) }
        }
        let segments = expr.components(separatedBy: "/").filter { !$0.isEmpty && $0 != "" }
        var css = ""
        for seg in segments {
            if seg == "*" { css += "* "; continue }
            var s = seg
            if s.hasPrefix("@") { continue }
            if let re = try? NSRegularExpression(pattern: "\\[@?([a-zA-Z_-]+)\\s*=\\s*['\"]([^'\"]+)['\"]\\]", options: []) {
                let ns = s as NSString
                for m in re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)).reversed() {
                    let k = ns.substring(with: m.range(at: 1)), v = ns.substring(with: m.range(at: 2))
                    if k == "class" { s = (s as NSString).replacingCharacters(in: m.range, with: "." + v) }
                    else if k == "id" { s = (s as NSString).replacingCharacters(in: m.range, with: "#" + v) }
                    else { s = (s as NSString).replacingCharacters(in: m.range, with: "") }
                }
            }
            if let re = try? NSRegularExpression(pattern: "\\[(\\d+)\\]", options: []) {
                let ns = s as NSString
                if let m = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
                    s = (s as NSString).replacingCharacters(in: m.range, with: ":nth-child(\(ns.substring(with: m.range(at: 1))))")
                }
            }
            css += s + " "
        }
        let trimmed = css.trimmingCharacters(in: .whitespaces)
        return select(html, selector: attr == nil ? trimmed : trimmed + "@" + attr!)
    }

    // MARK: - JSONPath 子集

    func jsonPath(_ json: String, path: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []) else { return [] }
        var p = path
        if p.hasPrefix("$") { p = String(p.dropFirst()) }
        if p.hasPrefix(".") { p = String(p.dropFirst()) }
        let parts = p.components(separatedBy: ".").filter { !$0.isEmpty }
        var values: [Any] = [obj]
        for part in parts {
            var next: [Any] = []
            let star = part.hasSuffix("[*]") || part == "*"
            let key = part.replacingOccurrences(of: "[*]", with: "")
            for v in values {
                if star {
                    if let arr = v as? [Any] { next.append(contentsOf: arr) }
                    else if let d = v as? [String: Any] {
                        if key.isEmpty { next.append(contentsOf: d.values) }
                        else if let x = d[key] { if let a = x as? [Any] { next.append(contentsOf: a) } else { next.append(x) } }
                    }
                } else if let d = v as? [String: Any], let x = d[key] {
                    if let a = x as? [Any], part.hasSuffix("[*]") { next.append(contentsOf: a) } else { next.append(x) }
                }
            }
            values = next
        }
        return values.map { v -> String in
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            if let d = try? JSONSerialization.data(withJSONObject: v, options: []), let s = String(data: d, encoding: .utf8) { return s }
            return "\(v)"
        }
    }

    // MARK: - 正则替换

    func regexReplace(_ input: String, pattern: String, template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return input }
        let range = NSRange(location: 0, length: (input as NSString).length)
        return re.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    /// Legado 风格规则串统一入口：支持 ||（或）、##正则##替换、@css: / //xpath / $.jsonpath
    func apply(_ rule: String, content: String, baseURL: String? = nil) -> [String] {
        var text = content
        if RuleSafety.containsScript(rule) { return [] }
        // 规则串中的 ##pattern##replacement 段先做替换
        if rule.contains("##") {
            let segs = rule.components(separatedBy: "##")
            if segs.count >= 3 { text = regexReplace(text, pattern: segs[1], template: segs[2]) }
        }
        var result: [String] = []
        for alternative in rule.components(separatedBy: "||") {
            let a = alternative.trimmed
            if a.isEmpty { continue }
            if a.hasPrefix("//") || a.hasPrefix(".//") { result.append(contentsOf: xpath(text, expression: a)) }
            else if a.hasPrefix("$") { result.append(contentsOf: jsonPath(text, path: a)) }
            else if a.hasPrefix("@css:") || a.contains(".") || a.contains("#") || a.contains("[") || a.contains("@") {
                result.append(contentsOf: select(text, selector: a))
            } else if a.hasPrefix("##") { continue }
            else { result.append(a) }
            if !result.isEmpty { break }
        }
        if let base = baseURL {
            result = result.map { Self.absoluteURL($0, base: base) }
        }
        return result.map { $0.trimmed }.filter { !$0.isEmpty }
    }

    static func absoluteURL(_ url: String, base: String) -> String {
        if url.hasPrefix("http://") || url.hasPrefix("https://") { return url }
        guard let b = URL(string: base), let u = URL(string: url, relativeTo: b) else { return url }
        return u.absoluteString
    }

    static func fillTemplate(_ template: String, values: [String: String]) -> String {
        var out = template
        for (k, v) in values { out = out.replacingOccurrences(of: "{{\(k)}}", with: v) }
        return out
    }
}
