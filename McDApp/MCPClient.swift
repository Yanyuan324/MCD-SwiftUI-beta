import Foundation

enum MCPError: LocalizedError {
    case noToken
    case http(Int, String)
    case message(String)
    var errorDescription: String? {
        switch self {
        case .noToken: return "还没填 Token，去「我的」-「设置」里填"
        case .http(let code, let body): return "请求失败（\(code)）：\(body.prefix(200))"
        case .message(let m): return m
        }
    }
}

final class MCPClient {
    private var nextId = 1
    private var initialized = false
    private var sessionId: String?
    private var initializeTask: Task<Void, Error>?
    private var generation = 0
    private let lock = NSLock()

    func reset() {
        lock.lock()
        initialized = false
        sessionId = nil
        initializeTask = nil
        generation += 1
        lock.unlock()
    }

    private func post(token: String, body: [String: JSONValue]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: URL(string: "https://mcp.mcd.cn")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        lock.lock()
        let sid = sessionId
        lock.unlock()
        if let sid { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        req.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw MCPError.message("网络异常") }
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
            lock.lock()
            sessionId = sid
            lock.unlock()
        }
        return (data, http)
    }

    private func parseRPC(_ data: Data) throws -> JSONValue {
        let text = String(decoding: data, as: UTF8.self)
        var candidates: [String] = []
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
            candidates.append(text)
        }
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("data:") {
                candidates.append(String(l.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
        }
        for c in candidates {
            if let d = c.data(using: .utf8),
               let v = try? JSONDecoder().decode(JSONValue.self, from: d),
               v.dict["result"] != nil || v.dict["error"] != nil {
                return v
            }
        }
        throw MCPError.message("看不懂服务器返回：\(text.prefix(200))")
    }

    private func rpc(token: String, method: String, params: [String: JSONValue]) async throws -> JSONValue {
        lock.lock()
        let id = nextId
        nextId += 1
        lock.unlock()
        let (data, http) = try await post(token: token, body: [
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "method": .string(method),
            "params": .object(params)
        ])
        if http.statusCode == 401 { throw MCPError.message("Token 无效或过期，去开放平台重新获取") }
        if http.statusCode == 429 { throw MCPError.message("请求太频繁，稍等一分钟") }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        let v = try parseRPC(data)
        if let err = v.dict["error"] {
            throw MCPError.message(err.str(["message"]).isEmpty ? "服务器报错" : err.str(["message"]))
        }
        return v.dict["result"] ?? .null
    }

    private func ensureInitialized(token: String) async throws {
        lock.lock()
        if initialized {
            lock.unlock()
            return
        }
        if let task = initializeTask {
            lock.unlock()
            try await task.value
            return
        }
        let gen = generation
        let task = Task<Void, Error> {
            _ = try await self.rpc(token: token, method: "initialize", params: [
                "protocolVersion": .string("2025-06-18"),
                "capabilities": .object([:]),
                "clientInfo": .object(["name": .string("McD-SwiftUI"), "version": .string("1.0.0")])
            ])
            _ = try? await self.post(token: token, body: [
                "jsonrpc": .string("2.0"),
                "method": .string("notifications/initialized")
            ])
            self.lock.lock()
            if self.generation == gen { self.initialized = true }
            self.lock.unlock()
        }
        initializeTask = task
        lock.unlock()
        do {
            try await task.value
        } catch {
            lock.lock()
            if generation == gen { initializeTask = nil }
            lock.unlock()
            throw error
        }
        lock.lock()
        if generation == gen { initializeTask = nil }
        lock.unlock()
    }

    func callTool(token: String, name: String, arguments: [String: JSONValue]) async throws -> JSONValue {
        let started = Date()
        do {
            let value = try await callToolInner(token: token, name: name, arguments: arguments)
            AppLog.log("mcp", "\(name) 成功 \(Int(Date().timeIntervalSince(started) * 1000))ms")
            return value
        } catch {
            AppLog.log("mcp", "\(name) 失败 \(Int(Date().timeIntervalSince(started) * 1000))ms：\(error.localizedDescription)")
            throw error
        }
    }

    private func callToolInner(token: String, name: String, arguments: [String: JSONValue]) async throws -> JSONValue {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { throw MCPError.noToken }
        try await ensureInitialized(token: t)
        let result = try await rpc(token: t, method: "tools/call", params: [
            "name": .string(name),
            "arguments": .object(arguments)
        ])
        if case .bool(true) = result.dict["isError"] ?? .null {
            let msg = result.dict["content"]?.list.first?.str(["text"]) ?? "工具调用失败"
            throw MCPError.message(msg)
        }
        if let structured = result.dict["structuredContent"] {
            return structured
        }
        let texts = (result.dict["content"]?.list ?? []).compactMap { item -> String? in
            let s = item.str(["text"])
            return s.isEmpty ? nil : s
        }
        for s in texts {
            if let d = s.data(using: .utf8),
               let v = try? JSONDecoder().decode(JSONValue.self, from: d) {
                return v
            }
            // 有些工具返回「字段说明 + 内嵌 JSON」，说明里也有花括号，
            // 逐个候选位置按括号配平提取，优先认带 data/success/code 的对象
            if let v = Self.embeddedJSON(in: s) {
                return v
            }
        }
        if let first = texts.first {
            return .object(["_text": .string(first)])
        }
        return result
    }

    static func embeddedJSON(in text: String) -> JSONValue? {
        var fallback: JSONValue?
        var searchFrom = text.startIndex
        while let open = text.range(of: "{", range: searchFrom..<text.endIndex) {
            var depth = 0
            var inString = false
            var escaped = false
            var idx = open.lowerBound
            var end: String.Index?
            while idx < text.endIndex {
                let ch = text[idx]
                if inString {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inString = false }
                } else if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        end = text.index(after: idx)
                        break
                    }
                }
                idx = text.index(after: idx)
            }
            if let end,
               let data = String(text[open.lowerBound..<end]).data(using: .utf8),
               let value = try? JSONDecoder().decode(JSONValue.self, from: data),
               !value.dict.isEmpty {
                if value.dict["data"] != nil || value.dict["success"] != nil || value.dict["code"] != nil {
                    return value
                }
                if fallback == nil { fallback = value }
            }
            searchFrom = text.index(after: open.lowerBound)
        }
        return fallback
    }
}
