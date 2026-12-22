import Foundation

struct UsageWindow: Identifiable {
    let id = UUID()
    let label: String
    let percent: Double
    let resetsAt: Date?
    var blocked = false
}

struct Reading: Identifiable {
    var id: String { name }
    let name: String
    let short: String
    var windows: [UsageWindow] = []
    var facts: [String] = []
    var note: String? = nil
    var error: String? = nil
    var asOf = Date()
    /// The latest fetch failed (a 429, a dropped connection); the values are from an earlier fetch.
    var stale = false

    var hasData: Bool { !windows.isEmpty || !facts.isEmpty }
    /// The menubar shows a prohibited sign instead of a percentage when current usage is unknown.
    var unknown: Bool { stale || binding == nil }
    /// The window closest to its limit; a blocked window always wins.
    var binding: UsageWindow? { windows.max { ($0.blocked ? 1000 : $0.percent) < ($1.blocked ? 1000 : $1.percent) } }
}

private func parseDate(_ s: String) -> Date? {
    // Server timestamps carry 3 or 6 fractional digits; drop them, second precision is enough.
    let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
    return ISO8601DateFormatter().date(from: trimmed)
}

private func keychain(_ service: String) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", service, "-w"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func getJSON(_ url: String, headers: [String: String], session: URLSession = .shared) async throws -> ([String: Any], Int) {
    var req = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    let (data, resp) = try await session.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    return (obj, code)
}

// MARK: Google — Antigravity CLI owns login and token refresh.

func googleReading(_ data: Data) -> Reading {
    struct Quota: Decodable {
        struct Command: Decodable { let data: Groups }
        struct Groups: Decodable { let groups: [Group] }
        struct Group: Decodable { let buckets: [Bucket] }
        struct Bucket: Decodable {
            let id: String
            let remaining_fraction: Double?
            let reset_time: String?
        }
        let command: Command
    }
    let failure = Reading(name: "Google Gemini", short: "GEM", error: "Gemini quota unavailable")
    guard let quota = try? JSONDecoder().decode(Quota.self, from: data) else { return failure }
    let buckets = quota.command.data.groups.flatMap(\.buckets)
    var reading = Reading(name: failure.name, short: failure.short)
    for (id, label) in [("gemini-5h", "5h"), ("gemini-weekly", "Weekly")] {
        guard let bucket = buckets.first(where: { $0.id == id }),
              let left = bucket.remaining_fraction, (0...1).contains(left) else { return failure }
        reading.windows.append(UsageWindow(label: label, percent: (1 - left) * 100,
            resetsAt: bucket.reset_time.flatMap(parseDate), blocked: left == 0))
    }
    return reading
}

func readGoogle() async -> Reading {
    await Task.detached(priority: .utility) {
        let process = Process()
        let paths = ["/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return Reading(name: "Google Gemini", short: "GEM", error: "Antigravity CLI not found")
        }
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["usage", "--json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                if process.isRunning { process.terminate() }
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus == 0 { return googleReading(data) }
        } catch {}
        return Reading(name: "Google Gemini", short: "GEM", error: "Check agy usage and sign-in")
    }.value
}

// MARK: Claude — OAuth token Claude Code keeps in the Keychain

func readClaude() async -> Reading {
    var r = Reading(name: "Claude", short: "CC")
    guard let raw = keychain("Claude Code-credentials"),
          let blob = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
          let token = (blob["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String
    else { r.error = "No Claude Code login in Keychain"; return r }
    do {
        let (j, code) = try await getJSON("https://api.anthropic.com/api/oauth/usage", headers: [
            "Authorization": "Bearer \(token)", "anthropic-beta": "oauth-2025-04-20"])
        if code == 401 { r.error = "Token expired. Run Claude Code once to refresh."; return r }
        guard code == 200 else { r.error = "HTTP \(code)"; return r }
        if let limits = j["limits"] as? [[String: Any]], !limits.isEmpty {
            // Newer responses list every limit, including model-scoped weekly ones.
            for l in limits {
                guard let p = (l["percent"] as? NSNumber)?.doubleValue else { continue }
                let kind = l["kind"] as? String ?? ""
                let model = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                let label = kind == "session" ? "5 hour"
                    : kind == "weekly_all" ? "Weekly"
                    : model.map { "Weekly (\($0))" } ?? kind.replacingOccurrences(of: "_", with: " ").capitalized
                r.windows.append(UsageWindow(label: label, percent: p,
                    resetsAt: (l["resets_at"] as? String).flatMap(parseDate),
                    blocked: p >= 100 || (l["severity"] as? String).map { $0 == "blocked" || $0 == "exceeded" } == true))
            }
        } else {
            for (key, label) in [("five_hour", "5 hour"), ("seven_day", "Weekly")] {
                if let w = j[key] as? [String: Any], let u = (w["utilization"] as? NSNumber)?.doubleValue {
                    r.windows.append(UsageWindow(label: label, percent: u,
                        resetsAt: (w["resets_at"] as? String).flatMap(parseDate), blocked: u >= 100))
                }
            }
        }
        if r.windows.isEmpty { r.error = "Unexpected response" }
    } catch { r.error = error.localizedDescription }
    return r
}

// MARK: oc — OpenCode Go usage endpoint

func readOpenCode() async -> Reading {
    var r = Reading(name: "OpenCode Go", short: "OC")
    guard let key = keychain("dev.pi.opencode-api-key") else { r.error = "No key in Keychain"; return r }
    do {
        let (j, code) = try await getJSON("https://opencode.ai/zen/go/v1/usage",
                                          headers: ["Authorization": "Bearer \(key)"])
        guard code == 200, let u = j["usage"] as? [String: Any] else { r.error = "HTTP \(code)"; return r }
        for (key, label) in [("rolling", "5 hour"), ("weekly", "Weekly"), ("monthly", "Monthly")] {
            if let w = u[key] as? [String: Any], let p = (w["percent"] as? NSNumber)?.doubleValue {
                r.windows.append(UsageWindow(label: label, percent: p,
                    resetsAt: (w["resetsAt"] as? String).flatMap(parseDate),
                    blocked: (w["status"] as? String).map { $0 != "ok" } ?? (p >= 100)))
            }
        }
        if r.windows.isEmpty { r.error = "Unexpected response" }
    } catch { r.error = error.localizedDescription }
    return r
}

// MARK: Codex — live subscription usage, authenticated with the Codex login

func readCodex(authURL: URL? = nil, session: URLSession = .shared) async -> Reading {
    var r = Reading(name: "Codex", short: "GPT")
    let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    guard let data = try? Data(contentsOf: authURL ?? home.appendingPathComponent("auth.json")),
          let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tokens = auth["tokens"] as? [String: Any],
          let token = tokens["access_token"] as? String, !token.isEmpty
    else { r.error = "Could not read a Codex subscription token from auth.json."; return r }

    var headers = ["Authorization": "Bearer \(token)"]
    if let account = tokens["account_id"] as? String, !account.isEmpty {
        headers["ChatGPT-Account-Id"] = account
    }
    do {
        let (j, code) = try await getJSON("https://chatgpt.com/backend-api/wham/usage",
                                        headers: headers, session: session)
        if code == 401 { r.error = "Codex usage rejected the saved token (HTTP 401). Run Codex to refresh it."; return r }
        guard code == 200 else { r.error = "HTTP \(code)"; return r }
        return codexReading(j)
    } catch { r.error = error.localizedDescription }
    return r
}

func codexReading(_ json: [String: Any]) -> Reading {
    var r = Reading(name: "Codex", short: "GPT")
    guard let limits = json["rate_limit"] as? [String: Any] else {
        r.error = "Unexpected Codex usage response"; return r
    }
    for (key, label) in [("primary_window", "5 hour"), ("secondary_window", "Weekly")] {
        guard let window = limits[key] as? [String: Any],
              let used = (window["used_percent"] as? NSNumber)?.doubleValue,
              used.isFinite, used >= 0 else { continue }
        let reset = (window["reset_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        // Only the server can report usage after a reset; never infer zero from a timestamp.
        r.windows.append(UsageWindow(label: label, percent: used, resetsAt: reset, blocked: used >= 100))
    }
    if r.windows.isEmpty {
        r.error = "Unexpected Codex usage response"
    } else if limits["limit_reached"] as? Bool == true || limits["allowed"] as? Bool == false {
        let binding = r.windows.indices.max { r.windows[$0].percent < r.windows[$1].percent }!
        r.windows[binding].blocked = true
    }
    return r
}

// MARK: DeepSeek — prepaid balance

func readDeepSeek() async -> Reading {
    var r = Reading(name: "DeepSeek", short: "DS")
    guard let key = keychain("dev.pi.deepseek-api-key") else { r.error = "No key in Keychain"; return r }
    do {
        let (j, code) = try await getJSON("https://api.deepseek.com/user/balance",
                                          headers: ["Authorization": "Bearer \(key)"])
        guard code == 200, let infos = j["balance_infos"] as? [[String: Any]] else { r.error = "HTTP \(code)"; return r }
        for i in infos {
            if let cur = i["currency"] as? String, let bal = i["total_balance"] as? String {
                r.facts.append("Balance \(cur == "USD" ? "$" : cur + " ")\(bal)")
            }
        }
        if (j["is_available"] as? Bool) == false { r.error = "Balance too low to serve requests" }
        if r.facts.isEmpty && r.error == nil { r.error = "Unexpected response" }
    } catch { r.error = error.localizedDescription }
    return r
}

// MARK: DeepInfra — billing state (no usage endpoint exists)

func readDeepInfra() async -> Reading {
    var r = Reading(name: "DeepInfra", short: "DI")
    guard let key = keychain("dev.pi.deepinfra-api-key") else { r.error = "No key in Keychain"; return r }
    do {
        let (j, code) = try await getJSON("https://api.deepinfra.com/payment/checklist",
                                          headers: ["Authorization": "Bearer \(key)"])
        guard code == 200 else { r.error = "HTTP \(code)"; return r }
        if let recent = j["recent"] as? Double { r.facts.append(String(format: "Recent spend $%.2f", recent)) }
        if (j["suspended"] as? Bool) == true {
            r.error = "Suspended: \((j["suspend_reason"] as? String) ?? "unknown")"
        }
        if r.facts.isEmpty && r.error == nil { r.error = "Unexpected response" }
    } catch { r.error = error.localizedDescription }
    return r
}
