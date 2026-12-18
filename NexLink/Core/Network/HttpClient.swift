import Foundation

/// 异步 HTTP 客户端（M1）。
/// 线程约定（军 2026-12-17：主线程只做必须等待的事务）：URLSession 的 IO 与
/// JSONDecoder 均在后台线程，await 回来才回调用方——天然满足「非必须等待的
/// 网络处理不占主线程」，不需要 PC 端 HttpMgr 那样的专用解析线程。
///
/// 鉴权口径：服务端 `Cookie: _a`（勿 Bearer）。
/// 续期链（对齐 PC/安卓，run/ios_l1_auth.py 生产验证过）：
///   401 → POST /auth/token/refresh {openId, clientType, token(旧), refreshToken}
///        → {newToken, expire, refreshToken}（refreshToken 每次轮换，旧值立即失效 00015）
///        → 原请求重放一次。
final class HttpClient {
    static let shared = HttpClient()

    /// 持有凭据以支持 401 续期重放；由 AuthService 注入
    var credentialProvider: () -> StoredCredential? = { nil }
    /// 续期成功后回调（ AuthService 存新凭据）
    var onRefreshed: ((StoredCredential) -> Void)?
    /// 续期失败（00015）回调 → 回登录页
    var onRefreshInvalid: (() -> Void)?

    private let session: URLSession
    /// 续期互斥：并发 401 只触发一次 refresh，其余等待复用结果
    private let refreshLock = NSLock()
    private var refreshInFlight: Task<StoredCredential, Error>?

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30   // 对齐 PC HttpRequestConfig timeoutMs=30000
        cfg.timeoutIntervalForResource = 60
        cfg.httpShouldSetCookies = false     // 显式带 _a，不依赖共享 CookieStorage
        session = URLSession(configuration: cfg)
    }

    // MARK: - 请求

    /// POST JSON（body 编码 → 信封解码）。`replayOn401` 由续期重放内部置 false 防递归。
    func post<T: Decodable>(_ path: String,
                            body: [String: Any],
                            as type: T.Type,
                            replayOn401: Bool = true,
                            base: String = Config.subscriberBase.absoluteString) async throws -> T {
        var req = try jsonRequest(path: path, method: "POST", body: body, base: base)
        applyAuth(&req)

        let (data, resp) = try await rawSend(req)
        if resp.statusCode == 401 && replayOn401 {
            return try await refreshAndReplay(path: path, body: body, as: type, base: base)
        }
        return try decode(data)
    }

    /// POST 并返回原始 body 数据（信封自行解析——消息同步接口字段弱类型，走 JsonRow）
    func postBody(_ path: String,
                  body: [String: Any],
                  replayOn401: Bool = true,
                  base: String = Config.subscriberBase.absoluteString) async throws -> Data {
        var req = try jsonRequest(path: path, method: "POST", body: body, base: base)
        applyAuth(&req)

        let (data, resp) = try await rawSend(req)
        if resp.statusCode == 401 && replayOn401 {
            _ = try await refreshCredential()
            return try await postBody(path, body: body, replayOn401: false, base: base)
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw ApiError.biz(code: String(resp.statusCode), message: "请求失败")
        }
        return data
    }

    /// POST multipart/form-data（M4 文件上传：/file/upload，Spring @RequestParam MultipartFile）。
    /// 401 → 续期 → 重放一次（对齐 postBody 语义）。返回原始 body（信封由调用方解析）。
    func postMultipart(_ path: String,
                       contentType: String,
                       body: Data,
                       base: String = Config.serverBase.absoluteString) async throws -> Data {
        func build() throws -> URLRequest {
            guard let url = URL(string: base + path) else {
                throw ApiError.badResponse("bad url: \(path)")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            return req
        }
        var req = try build()
        applyAuth(&req)

        let (data, resp) = try await rawSend(req)
        if resp.statusCode == 401 {
            _ = try await refreshCredential()
            var replay = try build()
            applyAuth(&replay)
            let (data2, resp2) = try await rawSend(replay)
            guard (200..<300).contains(resp2.statusCode) else {
                throw ApiError.biz(code: String(resp2.statusCode), message: "上传失败")
            }
            return data2
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw ApiError.biz(code: String(resp.statusCode), message: "上传失败")
        }
        return data
    }

    /// GET 并返回原始 body 数据
    func getBody(_ path: String,
                 base: String = Config.subscriberBase.absoluteString) async throws -> Data {
        var req = try jsonRequest(path: path, method: "GET", body: nil, base: base)
        applyAuth(&req)

        let (data, resp) = try await rawSend(req)
        if resp.statusCode == 401 {
            _ = try await refreshCredential()
            var replay = try jsonRequest(path: path, method: "GET", body: nil, base: base)
            applyAuth(&replay)
            let (data2, resp2) = try await rawSend(replay)
            guard (200..<300).contains(resp2.statusCode) else {
                throw ApiError.biz(code: String(resp2.statusCode), message: "登录态校验失败")
            }
            return data2
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw ApiError.biz(code: String(resp.statusCode), message: "请求失败")
        }
        return data
    }

    /// GET（path 以 "/" 开头，拼在基址后）。401 → 续期 → **重放一次**（防递归）。
    func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        var req = try jsonRequest(path: path, method: "GET", body: nil)
        applyAuth(&req)

        let (data, resp) = try await rawSend(req)
        if resp.statusCode == 401 {
            _ = try await refreshCredential()
            var replay = try jsonRequest(path: path, method: "GET", body: nil)
            applyAuth(&replay)
            let (data2, resp2) = try await rawSend(replay)
            if resp2.statusCode == 401 {
                // 续期后仍 401：服务端明确拒绝，按 refreshInvalid 处理（不清凭据，
                // 由 onRefreshInvalid 链路决定）；避免无限循环
                throw ApiError.biz(code: "401", message: "登录态校验失败")
            }
            return try decode(data2)
        }
        return try decode(data)
    }

    /// 拼 URL：基址含路径段（/im-subscriber / /im-server），不能用 URL(string:relativeTo:)——
    /// 以 "/" 开头的相对 path 会丢基址路径段（踩坑记录）
    private func jsonRequest(path: String, method: String, body: [String: Any]?,
                             base: String = Config.subscriberBase.absoluteString) throws -> URLRequest {
        guard let url = URL(string: base + path) else {
            throw ApiError.badResponse("bad url: \(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    // MARK: - 续期

    /// 单飞续期：并发 401 共享同一个 Task（对齐安卓 ensureRefresh 的互斥语义）
    func refreshCredential() async throws -> StoredCredential {
        refreshLock.lock()
        if let inFlight = refreshInFlight {
            refreshLock.unlock()
            return try await inFlight.value
        }
        guard let cred = credentialProvider(), !cred.refreshToken.isEmpty else {
            refreshLock.unlock()
            onRefreshInvalid?()
            throw ApiError.refreshInvalid
        }
        let task = Task<StoredCredential, Error> { [weak self] in
            guard let self else { throw ApiError.network("client gone") }
            defer {
                self.refreshLock.lock()
                self.refreshInFlight = nil
                self.refreshLock.unlock()
            }
            // 契约（HttpApi.kt:213 + 生产实测）：请求体带旧 token 与 refreshToken
            let body: [String: Any] = [
                "openId": cred.openId,
                "clientType": Config.clientType,
                "token": cred.token,          // 旧 token（12h JWT，验签已失败也要带）
                "refreshToken": cred.refreshToken
            ]
            var req = try self.jsonRequest(path: "/auth/token/refresh", method: "POST", body: body)

            let (data, resp) = try await self.rawSend(req)
            // 00015 = refreshToken 失效（被轮换/过期）→ 只能重新密码登录
            if resp.statusCode == 400 {
                self.onRefreshInvalid?()
                throw ApiError.refreshInvalid
            }
            struct RefreshRsp: Decodable {
                let newToken: String
                let expire: Int64?
                let refreshToken: String
                let refreshExpire: Int64?
            }
            let env = try self.decodeEnvelope(RefreshRsp.self, data: data)
            guard env.isOK, let b = env.body else {
                throw ApiError.biz(code: env.code, message: env.message ?? "续期失败")
            }
            var next = cred
            next.token = b.newToken
            next.refreshToken = b.refreshToken   // 服务端每次刷新轮换
            next.issuedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            if let e = b.expire { next.expireSeconds = e }
            if let e = b.refreshExpire { next.refreshExpireSeconds = e }
            self.onRefreshed?(next)
            return next
        }
        refreshInFlight = task
        refreshLock.unlock()
        return try await task.value
    }

    private func refreshAndReplay<T: Decodable>(path: String,
                                                body: [String: Any],
                                                as type: T.Type,
                                                base: String) async throws -> T {
        _ = try await refreshCredential()
        return try await post(path, body: body, as: type, replayOn401: false, base: base)
    }

    // MARK: - 内部

    private func applyAuth(_ req: inout URLRequest) {
        if let cred = credentialProvider(), !cred.token.isEmpty {
            req.setValue("\(Config.authCookieName)=\(cred.token)",
                         forHTTPHeaderField: "Cookie")
        }
    }

    private func rawSend(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw ApiError.badResponse("non-http response")
            }
            return (data, http)
        } catch let e as ApiError {
            throw e
        } catch {
            // 连接失败/超时：调用方按「断网 ≠ 掉登录」处理
            throw ApiError.network(error.localizedDescription)
        }
    }

    /// 信封解码：00000 → body；业务错误 → ApiError.biz
    private func decode<T: Decodable>(_ data: Data) throws -> T {
        let env = try decodeEnvelope(T.self, data: data)
        guard env.isOK, let b = env.body else {
            throw ApiError.biz(code: env.code, message: env.message ?? "请求失败")
        }
        return b
    }

    private func decodeEnvelope<T: Decodable>(_ type: T.Type, data: Data) throws -> ApiEnvelope<T> {
        do {
            return try JSONDecoder().decode(ApiEnvelope<T>.self, from: data)
        } catch {
            throw ApiError.badResponse("envelope decode: \(error.localizedDescription)")
        }
    }
}
