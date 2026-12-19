import Foundation
import Security

/// Which AI answers. Naxus is bring-your-own: the user picks a provider in Settings → AI and the
/// request goes straight from their Mac to that provider. There is no Naxus server.
struct AIConfig {
    var provider: String   // an id from AI.presets
    var baseURL: String    // empty = the preset's URL
    var model: String      // empty = the preset's default (only Claude has one)
    var fast: Bool
}

enum AI {
    /// kind: "cli" = the local `claude` command, "anthropic" = Anthropic Messages API,
    /// "openai" = any server that speaks the OpenAI chat-completions format.
    static let presets: [[String: Any]] = [
        ["id": "claude-cli", "name": "Claude Code (your Claude subscription)", "kind": "cli", "url": "", "key": false,
         "note": "Uses the claude command already signed in on this Mac. No API key."],
        ["id": "anthropic", "name": "Anthropic API", "kind": "anthropic", "url": "https://api.anthropic.com", "key": true,
         "smart": "claude-opus-5-5", "quick": "claude-haiku-5-5", "keys": "https://platform.claude.com/settings/keys"],
        ["id": "openai", "name": "OpenAI", "kind": "openai", "url": "https://api.openai.com/v1", "key": true,
         "keys": "https://platform.openai.com/api-keys"],
        ["id": "gemini", "name": "Google Gemini", "kind": "openai", "url": "https://generativelanguage.googleapis.com/v1beta/openai", "key": true,
         "keys": "https://aistudio.google.com/apikey"],
        ["id": "openrouter", "name": "OpenRouter (many models, one key)", "kind": "openai", "url": "https://openrouter.ai/api/v1", "key": true,
         "keys": "https://openrouter.ai/keys"],
        ["id": "groq", "name": "Groq", "kind": "openai", "url": "https://api.groq.com/openai/v1", "key": true,
         "keys": "https://console.groq.com/keys"],
        ["id": "mistral", "name": "Mistral", "kind": "openai", "url": "https://api.mistral.ai/v1", "key": true,
         "keys": "https://console.mistral.ai/api-keys"],
        ["id": "ollama", "name": "Ollama (local, free)", "kind": "openai", "url": "http://localhost:11434/v1", "key": false,
         "note": "Runs on your Mac. Nothing leaves it."],
        ["id": "lmstudio", "name": "LM Studio (local, free)", "kind": "openai", "url": "http://localhost:1234/v1", "key": false,
         "note": "Runs on your Mac. Nothing leaves it."],
        ["id": "custom", "name": "Custom (OpenAI-compatible URL)", "kind": "openai", "url": "", "key": true,
         "note": "Any server with /chat/completions: vLLM, llama.cpp, LiteLLM, Azure, a company gateway…"],
    ]

    static func preset(_ id: String) -> [String: Any] { presets.first { $0["id"] as? String == id } ?? presets[0] }

    static func base(_ c: AIConfig) -> String {
        var b = c.baseURL.trimmingCharacters(in: .whitespaces)
        if b.isEmpty { b = preset(c.provider)["url"] as? String ?? "" }
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    static func model(_ c: AIConfig) -> String {
        if !c.model.isEmpty { return c.model }
        return preset(c.provider)[c.fast ? "quick" : "smart"] as? String ?? ""
    }

    /// Model ids the provider offers (`GET /models`), for the picker in Settings.
    static func listModels(_ c: AIConfig, done: @escaping ([String], String?) -> Void) {
        let p = preset(c.provider), kind = p["kind"] as? String ?? ""
        if kind == "cli" { done(["sonnet", "opus", "haiku"], nil); return }
        let b = base(c)
        guard !b.isEmpty, let url = URL(string: b + (kind == "anthropic" ? "/v1/models?limit=100" : "/models")) else { done([], "Enter the server URL first."); return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        authorize(&req, kind: kind, provider: c.provider)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            var ids: [String] = []
            var msg: String? = err?.localizedDescription
            if let data {
                if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    ids = (o["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
                        .map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
                }
                if ids.isEmpty && msg == nil { msg = errorText(data, status: status) }
            }
            let found = ids, problem = msg
            DispatchQueue.main.async { done(found, found.isEmpty ? (problem ?? "No models returned.") : nil) }
        }.resume()
    }

    static func authorize(_ req: inout URLRequest, kind: String, provider: String) {
        let key = Keychain.get(provider) ?? ""
        if kind == "anthropic" {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if !key.isEmpty {
            req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        if provider == "openrouter" { req.setValue("Naxus", forHTTPHeaderField: "X-Title") }
    }

    /// The provider's own error message when the body has one, else a short readable fallback.
    static func errorText(_ data: Data, status: Int) -> String {
        var o = try? JSONSerialization.jsonObject(with: data)
        if let a = o as? [Any] { o = a.first }
        if let d = o as? [String: Any] {
            if let e = d["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = d["error"] as? String { return m }
            if let m = d["message"] as? String { return m }
        }
        switch status {
        case 401, 403: return "The provider rejected the API key (\(status)). Check it in Settings → AI."
        case 404: return "Not found (404). Check the model name and server URL in Settings → AI."
        case 429: return "Rate limit or quota reached at the provider (429)."
        default:
            let s = String(data: data.prefix(300), encoding: .utf8) ?? ""
            return "The provider answered \(status). \(s)"
        }
    }
}

/// API keys live in the macOS Keychain (service "Naxus", one item per provider), never in prefs.json.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Naxus", kSecAttrAccount as String: account]
    }
    static func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ account: String, _ value: String) {
        SecItemDelete(query(account) as CFDictionary)
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// One streaming model call. No tools, no agent loop: page text in, answer out.
final class Brain {
    static let claudePath = ["/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                             NSHomeDirectory() + "/.local/bin/claude", NSHomeDirectory() + "/.claude/local/claude"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    private var current: Process?
    private var task: Task<Void, Never>?

    func cancel() { current?.terminate(); current = nil; task?.cancel(); task = nil }

    /// Streams text deltas to `onDelta` and the full text (or an error) to `onDone`, both on the main thread.
    func ask(prompt: String, system: String, config: AIConfig,
             onDelta: @escaping (String) -> Void, onDone: @escaping (String?, String?) -> Void) {
        let kind = AI.preset(config.provider)["kind"] as? String ?? "cli"
        if kind == "cli" {
            let m = config.model.isEmpty ? (config.fast ? "haiku" : "sonnet") : config.model
            askCLI(prompt: prompt, system: system, model: m, onDelta: onDelta, onDone: onDone); return
        }
        let base = AI.base(config), model = AI.model(config)
        guard !base.isEmpty, let url = URL(string: base + (kind == "anthropic" ? "/v1/messages" : "/chat/completions")) else {
            onDone(nil, "Enter the server URL in Settings → AI."); return
        }
        guard !model.isEmpty else { onDone(nil, "Pick a model in Settings → AI."); return }
        if AI.preset(config.provider)["key"] as? Bool == true, config.provider != "custom", Keychain.get(config.provider) == nil {
            onDone(nil, "Add your API key in Settings → AI."); return
        }
        var req = URLRequest(url: url, timeoutInterval: 300)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        AI.authorize(&req, kind: kind, provider: config.provider)
        let body: [String: Any] = kind == "anthropic"
            ? ["model": model, "max_tokens": 32000, "stream": true, "system": system,
               "messages": [["role": "user", "content": prompt]]]
            : ["model": model, "stream": true,
               "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let request = req

        task?.cancel()
        task = Task {
            var full = ""
            var failure: String? = nil
            do {
                let (bytes, resp) = try await URLSession.shared.bytes(for: request)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status >= 400 {
                    var data = Data()
                    for try await b in bytes { data.append(b); if data.count > 20_000 { break } }
                    failure = AI.errorText(data, status: status)
                } else {
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let o = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                        var piece = ""
                        if kind == "anthropic" {
                            let type = o["type"] as? String ?? ""
                            let delta = o["delta"] as? [String: Any] ?? [:]
                            if type == "content_block_delta", delta["type"] as? String == "text_delta" {
                                piece = delta["text"] as? String ?? ""
                            } else if type == "message_delta", delta["stop_reason"] as? String == "refusal" {
                                failure = "The model declined to answer this one."
                            } else if type == "error" {
                                failure = (o["error"] as? [String: Any])?["message"] as? String ?? "The provider reported an error."
                            }
                        } else {
                            if let e = o["error"] as? [String: Any] { failure = e["message"] as? String ?? "The provider reported an error." }
                            let choice = (o["choices"] as? [[String: Any]])?.first
                            piece = (choice?["delta"] as? [String: Any])?["content"] as? String ?? ""
                        }
                        if failure != nil { break }
                        if !piece.isEmpty {
                            full += piece
                            let p = piece
                            DispatchQueue.main.async { onDelta(p) }
                        }
                    }
                }
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { return }
                let local = base.contains("localhost") || base.contains("127.0.0.1")
                failure = local ? "Can't reach \(base). Is the local model server running?" : error.localizedDescription
            }
            if Task.isCancelled { return }
            if failure == nil && full.isEmpty { failure = "The model returned an empty answer." }
            let text = full, err = failure
            DispatchQueue.main.async { onDone(err == nil ? text : nil, err) }
        }
    }

    /// The `claude` CLI on the user's own subscription: no tools, no MCP, no project settings.
    private func askCLI(prompt: String, system: String, model: String,
                        onDelta: @escaping (String) -> Void, onDone: @escaping (String?, String?) -> Void) {
        guard let path = Brain.claudePath else {
            onDone(nil, "The claude command isn't installed. Choose another AI provider in Settings → AI."); return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                       "--tools", "", "--strict-mcp-config", "--no-session-persistence",
                       "--setting-sources", "user", "--model", model, "--system-prompt", system]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        env.removeValue(forKey: "ANTHROPIC_API_KEY")
        p.environment = env
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        let input = Pipe(), out = Pipe(), err = Pipe()
        p.standardInput = input; p.standardOutput = out; p.standardError = err
        current = p

        var buffer = Data(), full = "", gotDeltas = false
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { return }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if obj["type"] as? String == "stream_event",
                   let ev = obj["event"] as? [String: Any],
                   let delta = ev["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta", let t = delta["text"] as? String {
                    gotDeltas = true; full += t
                    DispatchQueue.main.async { onDelta(t) }
                } else if obj["type"] as? String == "result" {
                    let r = obj["result"] as? String ?? ""
                    let isErr = obj["is_error"] as? Bool ?? false
                    if !gotDeltas && !isErr { full = r; DispatchQueue.main.async { onDelta(r) } }
                    let text = full
                    DispatchQueue.main.async { onDone(isErr ? nil : text, isErr ? r : nil) }
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            if proc.terminationStatus != 0 && proc.terminationReason != .uncaughtSignal {
                let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                DispatchQueue.main.async { onDone(nil, e.isEmpty ? "claude exited \(proc.terminationStatus)" : e) }
            }
            DispatchQueue.main.async { if self?.current === proc { self?.current = nil } }
        }
        do { try p.run() } catch {
            onDone(nil, "Can't start claude at \(path): \(error.localizedDescription)"); return
        }
        input.fileHandleForWriting.write(prompt.data(using: .utf8)!)
        try? input.fileHandleForWriting.close()
    }
}
