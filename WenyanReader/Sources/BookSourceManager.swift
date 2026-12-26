import Foundation

/// 书源订阅：内置地址 + 镜像备用 + 去重 + 含脚本源过滤 + 失效源检测
final class BookSourceManager {
    static let shared = BookSourceManager()
    private let d = UserDefaults.standard
    private let customKey = "custom_subscriptions"

    var customSubscriptions: [String] {
        get { d.stringArray(forKey: customKey) ?? [] }
        set { d.set(newValue, forKey: customKey) }
    }

    func addSubscription(_ url: String) {
        let u = url.trimmed
        guard u.hasPrefix("http"), !customSubscriptions.contains(u) else { return }
        var list = customSubscriptions; list.append(u); customSubscriptions = list
    }

    func removeSubscription(_ url: String) {
        customSubscriptions = customSubscriptions.filter { $0 != url }
    }

    /// 自动联网获取书源；全部失败时仍返回内置公版声明式源，保证首次启动可用
    func autoFetch(force: Bool = false, completion: @escaping ([BookSource], String) -> Void) {
        let subs = BuiltinSources.subscriptions + customSubscriptions
        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [BookSource] = []
        var success = 0

        for u in subs {
            group.enter()
            // 大订阅（yck-novel 约 3MB）需要更长超时
            HTTPClient.get(u, timeout: 25) { data, resp in
                defer { group.leave() }
                guard let data = data, let r = resp, (200...299).contains(r.statusCode) else { return }
                let parsed = BuiltinSources.parseSources(data)
                if !parsed.isEmpty {
                    lock.lock(); collected.append(contentsOf: parsed); success += 1; lock.unlock()
                }
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            var list = collected.unique { $0.url }
            // 四条订阅合计数百个合规声明式源，保留更多可用源供聚合搜索
            list = Array(list.prefix(360))
            let builtin = BuiltinSources.fallbackSources()
            list = (list + builtin).unique { $0.id }
            self.probe(list) { checked in
                let enabled = checked.filter { $0.enabled && $0.healthy }.count
                let msg = success > 0
                    ? "已联网获取 \(success) 个自定义订阅，去重后 \(checked.count - builtin.count) 个合规声明式源，可用 \(enabled) 个（默认使用内置公版古籍通道）"
                    : "已启用内置公版通道：\(ClassicCatalogService.shared.catalogCount) 部精校古籍 + 子衿公版馆藏 + 维基文库 + 离线书库；网络小说订阅已按偏好移除"
                completion(checked, msg)
            }
        }
    }

    /// 失效源检测：对前若干个源做轻量探活，失败的源标记 healthy=false
    func probe(_ sources: [BookSource], completion: @escaping ([BookSource]) -> Void) {
        var list = sources
        let candidates = list.enumerated().filter { !$0.element.id.hasPrefix("builtin-") }.prefix(10)
        guard !candidates.isEmpty else { completion(list); return }
        let group = DispatchGroup()
        let lock = NSLock()
        var failed: [Int] = []
        for (idx, s) in candidates {
            group.enter()
            HTTPClient.get(s.url, headers: s.headers, timeout: 6) { _, resp in
                // 仅明确服务端错误才判失效；国内站点偶发超时不误杀（搜索也不再依赖 healthy）
                if let r = resp, r.statusCode >= 500 { lock.lock(); failed.append(idx); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .global()) {
            for i in Set(failed) { list[i].healthy = false; list[i].lastCheck = Date().timeIntervalSince1970 }
            completion(list)
        }
    }

    /// 导入本地书源文件内容（Legado JSON）
    func importSources(data: Data, into existing: [BookSource]) -> ([BookSource], Int) {
        let parsed = BuiltinSources.parseSources(data)
        let merged = (existing + parsed).unique { $0.id }
        return (merged, parsed.count)
    }
}
