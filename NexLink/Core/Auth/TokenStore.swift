import Foundation

/// token 本地持久化（M1）。
/// 决议口径：仅模拟器测试、不上架 → UserDefaults 足够；字段键名与安卓
/// `account_token::{openId}:{clientType}` 心智对齐（iOS 单用户单容器无需拼接键）。
/// 后续如需真机/上架，把实现换成 Keychain 即可（接口不变）。
struct StoredCredential: Codable, Equatable {
    var openId: String
    var userName: String
    var token: String
    var refreshToken: String
    /// token 签发时间（本地时钟，毫秒）——用于启动时判断是否需要主动续期
    var issuedAtMs: Int64
    /// token 有效期（秒，服务端 expire 下发）
    var expireSeconds: Int64
    /// refreshToken 有效期（秒，服务端 refreshExpire 下发）
    var refreshExpireSeconds: Int64

    /// token 剩余有效期（秒，负数=已过期）。**客户端必须自己巡检**：
    /// 服务端 WS 心跳只续 Redis TTL、不改 JWT exp。
    func tokenRemainingSeconds(now: Date = Date()) -> Int64 {
        let elapsed = Int64(now.timeIntervalSince1970) - issuedAtMs / 1000
        return expireSeconds - elapsed
    }
}

protocol TokenStoring: AnyObject {
    func load() -> StoredCredential?
    func save(_ c: StoredCredential)
    func clear()
}

final class UserDefaultsTokenStore: TokenStoring {
    private let key = "nexlink.credential"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> StoredCredential? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(StoredCredential.self, from: data)
    }

    func save(_ c: StoredCredential) {
        if let data = try? JSONEncoder().encode(c) {
            defaults.set(data, forKey: key)
        }
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
