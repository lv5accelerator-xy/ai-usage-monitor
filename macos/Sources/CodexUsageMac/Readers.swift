import Foundation
import Security

struct QuotaWindow: Identifiable {
    let id: String
    let label: String
    let remaining: Double      // 0...100
    let resetsAt: Date?
}

struct ProviderStatus: Identifiable {
    let id: String
    let name: String
    var plan: String?
    var windows: [QuotaWindow] = []
    var error: String?
    var fetchedAt: Date?

    var lowest: Double? { windows.map(\.remaining).min() }
}

private func clamp(_ v: Double) -> Double { max(0, min(100, v)) }

private func windowLabel(minutes: Int, index: Int) -> (String, String) {
    if minutes > 0 && minutes <= 360 { return ("5h", "5 小时") }
    if minutes >= 10000 { return ("weekly", "每周") }
    if minutes >= 1440 { return ("days\(minutes)", "\(Int((Double(minutes) / 1440).rounded())) 天") }
    return ("w\(index)", "窗口 \(index + 1)")
}

// MARK: - Codex (local app-server JSON-RPC, same path as the Windows app)

enum CodexReader {
    static func findCLI() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let custom = ProcessInfo.processInfo.environment["CODEX_CLI"] { candidates.append(custom) }
        candidates += [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.local/bin/codex",
            "\(home)/.npm-global/bin/codex",
            "\(home)/.bun/bin/codex",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    final class LineReader {
        let handle: FileHandle
        var buffer = Data()
        init(_ handle: FileHandle) { self.handle = handle }
        func next() -> String? {
            while true {
                if let nl = buffer.firstIndex(of: 10) {
                    let line = buffer[buffer.startIndex..<nl]
                    buffer = Data(buffer[(nl + 1)...])
                    return String(decoding: line, as: UTF8.self)
                }
                let chunk = handle.availableData
                if chunk.isEmpty { return nil }
                buffer.append(chunk)
                if buffer.count > 4 * 1024 * 1024 { return nil }
            }
        }
    }

    static func read() -> ProviderStatus {
        var status = ProviderStatus(id: "codex", name: "Codex")
        guard let cli = findCLI() else {
            status.error = "未找到 Codex：请安装 ChatGPT 桌面版或 Codex CLI 并登录。"
            return status
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["app-server", "--listen", "stdio://"]
        var env = ProcessInfo.processInfo.environment
        env["CODEX_NON_INTERACTIVE"] = "1"
        process.environment = env
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            status.error = "无法启动 Codex。"
            return status
        }
        // Hard deadline: killing the process ends the blocking reads below.
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: deadline)
        defer {
            deadline.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        let reader = LineReader(output.fileHandleForReading)
        func send(_ object: [String: Any]) {
            guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
            data.append(10)
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
        func wait(_ id: String) -> [String: Any]? {
            while let line = reader.next() {
                guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
                if "\(obj["id"] ?? "")" == id { return obj }
            }
            return nil
        }
        send(["method": "initialize", "id": "1", "params": ["clientInfo": ["name": "codex-usage-mac", "version": "1.0"], "capabilities": ["experimentalApi": true]]])
        guard wait("1") != nil else { status.error = "Codex 连接失败或超时。"; return status }
        send(["method": "initialized"])
        send(["method": "account/rateLimits/read", "id": "2", "params": NSNull()])
        guard let reply = wait("2") else { status.error = "Codex 额度读取超时。"; return status }
        if reply["error"] != nil { status.error = "Codex 未能读取额度：请在 ChatGPT/Codex 中重新登录。"; return status }
        let result = reply["result"] as? [String: Any] ?? [:]
        var snapshot = result["rateLimits"] as? [String: Any]
        if snapshot == nil, let map = result["rateLimitsByLimitId"] as? [String: Any] {
            snapshot = (map["codex"] as? [String: Any]) ?? map.values.compactMap { $0 as? [String: Any] }.first
        }
        guard let snap = snapshot else { status.error = "Codex 未提供额度信息。"; return status }
        if let plan = snap["planType"] as? String, !plan.isEmpty { status.plan = plan.capitalized }
        for (index, key) in ["primary", "secondary"].enumerated() {
            guard let raw = snap[key] as? [String: Any], let used = (raw["usedPercent"] as? NSNumber)?.doubleValue else { continue }
            let minutes = (raw["windowDurationMins"] as? NSNumber)?.intValue ?? 0
            let (id, label) = windowLabel(minutes: minutes, index: index)
            var reset: Date?
            if let s = (raw["resetsAt"] as? NSNumber)?.doubleValue, s > 0 { reset = Date(timeIntervalSince1970: s) }
            status.windows.append(QuotaWindow(id: id, label: label, remaining: 100 - clamp(used), resetsAt: reset))
        }
        if status.windows.isEmpty { status.error = "Codex 未返回额度窗口。" }
        status.fetchedAt = Date()
        return status
    }
}

// MARK: - Claude (subscription usage API with Claude Code's OAuth login)
//
// The token is read for one request and never written, logged or refreshed:
// refreshing would rotate Claude Code's refresh token and could sign it out.

final class ClaudeReader {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private var cached: ProviderStatus?
    private var cachedAt = Date.distantPast
    private let minInterval: TimeInterval = 120

    private func credentials() -> [String: Any]? {
        // Claude Code on macOS keeps its login in the Keychain; older installs use a file.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let oauth = obj["claudeAiOauth"] as? [String: Any] {
            return oauth
        }
        let base = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
        let file = URL(fileURLWithPath: base).appendingPathComponent(".credentials.json")
        if let data = try? Data(contentsOf: file),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let oauth = obj["claudeAiOauth"] as? [String: Any] {
            return oauth
        }
        return nil
    }

    private static func plan(_ oauth: [String: Any]) -> String {
        var plan = (oauth["subscriptionType"] as? String)?.capitalized ?? "Claude"
        if let tier = oauth["rateLimitTier"] as? String,
           let range = tier.range(of: #"(\d+)x"#, options: .regularExpression) {
            plan += " " + tier[range]
        }
        return plan
    }

    private static func message(for code: Int) -> String {
        switch code {
        case 401, 403: return "Claude 登录已过期：打开 Claude Code 运行一次（必要时 /login）。"
        case 429: return "Claude 用量接口暂时限流，稍后自动重试。"
        case 500...: return "Claude 服务器暂时不可用，稍后自动重试。"
        case 0: return "无法连接 Claude 服务器，请检查网络或代理。"
        default: return "Claude 用量读取失败（HTTP \(code)）。"
        }
    }

    func read() -> ProviderStatus {
        if let cached, Date().timeIntervalSince(cachedAt) < minInterval { return cached }
        var status = ProviderStatus(id: "claude", name: "Claude")
        guard let oauth = credentials(), let token = oauth["accessToken"] as? String, !token.isEmpty else {
            status.error = "未检测到 Claude Code 登录：安装 Claude Code 并用订阅账号登录。"
            return status
        }
        status.plan = Self.plan(oauth)
        var request = URLRequest(url: Self.usageURL, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("codex-usage-mac", forHTTPHeaderField: "User-Agent")
        let done = DispatchSemaphore(value: 0)
        var body: Data?, code = 0
        URLSession.shared.dataTask(with: request) { data, response, _ in
            body = data
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
            done.signal()
        }.resume()
        done.wait()
        guard code == 200, let data = body,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            // Keep showing recent numbers through brief outages.
            if (code == 0 || code == 429 || code >= 500), var old = cached, Date().timeIntervalSince(cachedAt) < 900 {
                old.error = nil
                return old
            }
            status.error = Self.message(for: code == 200 ? -1 : code)
            return status
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        for (key, id, label) in [("five_hour", "5h", "5 小时"), ("seven_day", "weekly", "每周"),
                                 ("seven_day_opus", "opus", "Opus 周"), ("seven_day_sonnet", "sonnet", "Sonnet 周")] {
            guard let raw = obj[key] as? [String: Any], let used = (raw["utilization"] as? NSNumber)?.doubleValue else { continue }
            var reset: Date?
            if let text = raw["resets_at"] as? String { reset = iso.date(from: text) ?? isoPlain.date(from: text) }
            status.windows.append(QuotaWindow(id: id, label: label, remaining: 100 - clamp(used), resetsAt: reset))
        }
        if status.windows.isEmpty { status.error = "Claude 未返回订阅额度（API Key 账号没有订阅额度）。" }
        status.fetchedAt = Date()
        cached = status
        cachedAt = Date()
        return status
    }
}
