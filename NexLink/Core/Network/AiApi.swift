import Foundation

/// NexLinkBot AI 问答接口（M6，im-mcp；对齐安卓 HttpApi AI 段）。
/// 基址 Config.mcpBase（/im-mcp），鉴权同口径 `Cookie: _a`。
/// - /llm/list：模型配置清单
/// - /sessions、/sessions/{sid}/messages、DELETE /sessions/{sid}：会话管理
/// - POST /chat/stream：SSE 流式问答（session/reasoning/delta/done/error 五种事件）
/// - POST /chat/stop：中断当前流
enum AiApi {

    // MARK: - 模型

    struct LlmOption {
        let id: String
        let name: String
        let vendor: String
        let models: [String]
        let defaultModel: String
    }

    /// 服务端 ResultEntity body：[{id,name,vendor,models,defaultModel,maxTokens,temperature}]
    static func llmList() async throws -> [LlmOption] {
        let data = try await HttpClient.shared.getBody("/llm/list", base: Config.mcpBase)
        let env = try JSONDecoder().decode(EnvelopeAny.self, from: data)
        guard env.isOK, let body = env.body as? [[String: Any]] else {
            throw ApiError.badResponse("llm/list envelope")
        }
        return body.map { row in
            let r = JsonRow(row)
            return LlmOption(
                id: r.str("id", "llmConfigId", "_id") ?? "",
                name: r.str("name") ?? "",
                vendor: r.str("vendor") ?? "",
                models: (r.rawArr(["models"]) as? [Any])?.compactMap { $0 as? String } ?? [],
                defaultModel: r.str("defaultModel") ?? ""
            )
        }.filter { !$0.id.isEmpty }
    }

    // MARK: - 会话管理（服务端权威源，仅同步；本地主路径见 AiStore）

    struct SessionBrief {
        let sessionId: String
        let title: String
        let createTime: Int64
        let updateTime: Int64
    }

    struct AiMsg {
        let role: String
        let text: String
    }

    /// 会话列表（update_time 倒序，服务端只给最近 pageSize 条）
    static func sessions(pageSize: Int = 50) async throws -> [SessionBrief] {
        let data = try await HttpClient.shared.getBody("/sessions?pageNo=1&pageSize=\(pageSize)", base: Config.mcpBase)
        let env = try JSONDecoder().decode(EnvelopeAny.self, from: data)
        guard env.isOK, let body = env.body as? [[String: Any]] else {
            throw ApiError.badResponse("sessions envelope")
        }
        return body.compactMap { row in
            let r = JsonRow(row)
            guard let sid = r.str("sessionId"), !sid.isEmpty else { return nil }
            let create = r.int64("createTime") ?? 0
            var update = r.int64("updateTime") ?? 0
            if update <= 0 { update = create }   // 安卓同口径：updateTime 缺省回落 createTime
            return SessionBrief(sessionId: sid, title: r.str("title") ?? "",
                                createTime: create, updateTime: update)
        }
    }

    /// 会话消息（create_time 升序）。role 取 role，正文取 content（兼容 text）。
    static func sessionMessages(_ sessionId: String) async throws -> [AiMsg] {
        let data = try await HttpClient.shared.getBody(
            "/sessions/\(urlEnc(sessionId))/messages?limit=200", base: Config.mcpBase)
        let env = try JSONDecoder().decode(EnvelopeAny.self, from: data)
        guard env.isOK, let body = env.body as? [String: Any],
              let arr = body["messages"] as? [[String: Any]] else {
            throw ApiError.badResponse("session messages envelope")
        }
        return arr.compactMap { row in
            let r = JsonRow(row)
            guard let role = r.str("role"), !role.isEmpty else { return nil }
            let text = r.str("content", "text") ?? ""
            // 安卓同口径：正文空且非 user 的行丢弃（服务端可能落了空的 assistant 占位）
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && role != "user" { return nil }
            return AiMsg(role: role, text: text)
        }
    }

    /// 删除会话（服务端软删）
    static func deleteSession(_ sessionId: String) async throws {
        var req = try request(path: "/sessions/\(urlEnc(sessionId))", method: "DELETE")
        applyAuth(&req)
        let (_, resp) = try await send(req)
        if resp.statusCode == 401 {
            _ = try await HttpClient.shared.refreshCredential()
            var replay = try request(path: "/sessions/\(urlEnc(sessionId))", method: "DELETE")
            applyAuth(&replay)
            let (_, resp2) = try await send(replay)
            guard (200..<300).contains(resp2.statusCode) else {
                throw ApiError.biz(code: String(resp2.statusCode), message: "删除失败")
            }
            return
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw ApiError.biz(code: String(resp.statusCode), message: "删除失败")
        }
    }

    // MARK: - 流式问答

    /// SSE 流式问答：onEvent(event, normalizedText) 在流读取线程回调（UI 侧自行跳主线程）。
    /// 返回 sessionId（安卓同款：session 事件里拿，缺省回落入参）。
    /// 401 → 续期 → 整流重放一次（对齐 HttpClient 其他方法语义）。
    @discardableResult
    static func chatStream(content: String,
                           sessionId: String?,
                           llmConfigId: String?,
                           model: String?,
                           onEvent: @escaping (String, String) -> Void) async throws -> String {
        var body: [String: Any] = ["content": content]
        if let sessionId, !sessionId.isEmpty { body["sessionId"] = sessionId }
        if let llmConfigId, !llmConfigId.isEmpty { body["llmConfigId"] = llmConfigId }
        if let model, !model.isEmpty { body["model"] = model }

        func build() throws -> URLRequest {
            var req = try request(path: "/chat/stream", method: "POST")
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return req
        }

        do {
            return try await streamRequest(try build(), fallbackSid: sessionId ?? "", onEvent: onEvent)
        } catch let e as ApiError {
            // 401：续期后整流重放一次（首条 session 事件已可能回调过，重放时 UI 按 upsert 语义收敛）
            if case .biz(let code, _) = e, code == "401" {
                _ = try await HttpClient.shared.refreshCredential()
                return try await streamRequest(try build(), fallbackSid: sessionId ?? "", onEvent: onEvent)
            }
            throw e
        }
    }

    private static func streamRequest(_ req: URLRequest,
                                      fallbackSid: String,
                                      onEvent: @escaping (String, String) -> Void) async throws -> String {
        var parser = SseParser()
        var sid = fallbackSid

        let (bytes, resp) = try await sendStream(req)
        if resp.statusCode == 401 {
            throw ApiError.biz(code: "401", message: "AI 登录态校验失败")
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw ApiError.biz(code: String(resp.statusCode), message: "AI 服务请求失败 \(resp.statusCode)")
        }

        for try await line in bytes.lines {
            guard let ev = parser.feed(line) else { continue }
            if ev.event == "session" {
                let s = SseParser.sessionId(from: ev.data)
                if !s.isEmpty { sid = s }
            }
            onEvent(ev.event, SseParser.normalize(ev.event, data: ev.data, sessionId: sid))
        }
        return sid
    }

    /// 中断当前会话的流式问答（服务端 isCancelled 置位 → 流尽快收尾）
    static func chatStop(_ sessionId: String) async throws {
        try await HttpClient.shared.postBody("/chat/stop",
                                             body: ["sessionId": sessionId],
                                             base: Config.mcpBase)
    }

    // MARK: - 内部

    /// ResultEntity 泛型 Any 信封（body 是数组/字典不定，JsonRow 解析）
    private struct EnvelopeAny: Decodable {
        let code: String
        let message: String?
        let body: Any?

        var isOK: Bool { code == "00000" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            code = try c.decode(String.self, forKey: .code)
            message = try? c.decode(String.self, forKey: .message)
            body = try? c.decode(AnyJSON.self, forKey: .body).value
        }
        enum CodingKeys: String, CodingKey { case code, message, body }
    }

    private struct AnyJSON: Decodable {
        let value: Any
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { value = b }
            else if let n = try? c.decode(Double.self) { value = n }
            else if let s = try? c.decode(String.self) { value = s }
            else if let a = try? c.decode([AnyJSON].self) { value = a.map { $0.value } }
            else if let o = try? c.decode([String: AnyJSON].self) { value = o.mapValues { $0.value } }
            else { value = NSNull() }
        }
    }

    private static func urlEnc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func request(path: String, method: String) throws -> URLRequest {
        guard let url = URL(string: Config.mcpBase + path) else {
            throw ApiError.badResponse("bad url: \(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return req
    }

    private static func applyAuth(_ req: inout URLRequest) {
        if let cred = HttpClient.shared.credentialProvider(), !cred.token.isEmpty {
            req.setValue("\(Config.authCookieName)=\(cred.token)", forHTTPHeaderField: "Cookie")
        }
    }

    private static func send(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, resp) = try await urlSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw ApiError.badResponse("non-http response")
            }
            return (data, http)
        } catch let e as ApiError {
            throw e
        } catch {
            throw ApiError.network(error.localizedDescription)
        }
    }

    private static func sendStream(_ req: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        do {
            let (bytes, resp) = try await urlSession.bytes(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw ApiError.badResponse("non-http response")
            }
            return (bytes, http)
        } catch let e as ApiError {
            throw e
        } catch {
            throw ApiError.network(error.localizedDescription)
        }
    }

    /// SSE 专用会话：读超时放宽（服务端 LLM read-timeout 300s），连接超时 30s
    private static let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 600
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()
}
