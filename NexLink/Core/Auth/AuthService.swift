import Foundation

/// 登录与账号服务（M1，对齐安卓 `repo/Session.kt` + PC `sdk/auth/AuthService`）。
/// 契约（run/ios_l1_auth.py 生产 ALL PASS）：
/// - 登录  POST /auth/login {type:2, phone, password, clientType:"MOBILE", deviceInfo}
///         → body {token, refreshToken, expire:43200, refreshExpire:2592000, account{...}}
/// - 错密码 → HTTP 401 + 00012
/// - 续期  POST /auth/token/refresh（HttpClient 内建单飞 + 原请求重放一次）
final class AuthService {
    static let shared = AuthService()

    private let http: HttpClient
    private let store: TokenStoring

    init(http: HttpClient = .shared, store: TokenStoring = UserDefaultsTokenStore()) {
        self.http = http
        self.store = store
        http.credentialProvider = { [store] in store.load() }
        http.onRefreshed = { [store] cred in store.save(cred) }
        // 00015 → 清凭据；回登录页由 Session 监听 phase 驱动（此处只清数据）
        http.onRefreshInvalid = { [store] in store.clear() }
    }

    struct LoginResult: Equatable {
        let openId: String
        let userName: String
    }

    // MARK: - 登录

    func login(phone: String, password: String) async throws -> LoginResult {
        struct LoginRsp: Decodable {
            let token: String
            let refreshToken: String?
            let expire: Int64?
            let refreshExpire: Int64?
            let account: Account?
            struct Account: Decodable {
                let userId: String?
                let name: String?
                let openId: String?
            }
        }
        let body: [String: Any] = [
            "type": 2,
            "phone": phone,
            "password": password,
            "clientType": Config.clientType,
            "deviceInfo": "iOS-simulator"
        ]
        do {
            let rsp = try await http.post("/auth/login", body: body, as: LoginRsp.self)
            let cred = StoredCredential(
                openId: rsp.account?.userId ?? rsp.account?.openId ?? phone,
                userName: rsp.account?.name ?? phone,
                token: rsp.token,
                refreshToken: rsp.refreshToken ?? "",
                issuedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                expireSeconds: rsp.expire ?? Int64(Config.tokenExpireFallback),
                refreshExpireSeconds: rsp.refreshExpire ?? Int64(Config.refreshExpireFallback))
            store.save(cred)
            return LoginResult(openId: cred.openId, userName: cred.userName)
        } catch let e as ApiError {
            // 网络失败不落任何凭据（保持未登录态，用户重试）
            throw e
        }
    }

    // MARK: - 自动登录恢复

    /// 启动恢复（军规矩：**断网 ≠ 掉登录**，只有服务端明确拒绝才清态）：
    /// - 无凭据 → 未登录
    /// - token 未过期 → 直接恢复（离线也可进主界面，读本地库）
    /// - token 过期但 refreshToken 可用 → 静默续期；**续期请求网络失败时仍恢复离线态**
    ///   （对齐安卓 restoreOffline——不因网络问题把用户踢回登录页）
    /// - 服务端明确拒绝（00015）→ 已由 HttpClient 清凭据 → 未登录
    func restore() async -> LoginResult? {
        guard let cred = store.load() else { return nil }
        if cred.tokenRemainingSeconds() > 0 {
            return LoginResult(openId: cred.openId, userName: cred.userName)
        }
        do {
            let refreshed = try await http.refreshCredential()
            return LoginResult(openId: refreshed.openId, userName: refreshed.userName)
        } catch ApiError.network {
            // 断网：保登录态离线恢复
            return LoginResult(openId: cred.openId, userName: cred.userName)
        } catch {
            return nil
        }
    }

    func logout() {
        store.clear()
    }
}
