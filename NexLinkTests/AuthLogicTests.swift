import XCTest
@testable import NexLink

/// L0：登录链纯逻辑（无网络）。契约参照 run/ios_l1_auth.py（生产 ALL PASS）。
final class AuthLogicTests: XCTestCase {

    // MARK: 信封解码

    func testEnvelopeOK() throws {
        let json = #"{"code":"00000","message":"请求成功","body":{"newToken":"t2","refreshToken":"r2","expire":43200},"total":0}"#
        struct R: Decodable { let newToken: String; let refreshToken: String; let expire: Int64? }
        let env = try JSONDecoder().decode(ApiEnvelope<R>.self, from: Data(json.utf8))
        XCTAssertTrue(env.isOK)
        XCTAssertEqual(env.body?.newToken, "t2")
        XCTAssertEqual(env.body?.expire, 43200)
    }

    func testEnvelopeBizError() throws {
        // 00012 = 密码错误（HTTP 401 携带）
        let json = #"{"code":"00012","message":"账号或密码错误","body":null}"#
        struct R: Decodable { let x: String? }
        let env = try JSONDecoder().decode(ApiEnvelope<R>.self, from: Data(json.utf8))
        XCTAssertFalse(env.isOK)
        XCTAssertEqual(env.code, "00012")
    }

    // MARK: 凭据存取与过期计算

    private func makeCred(issuedAtMs: Int64, expire: Int64 = 43200) -> StoredCredential {
        StoredCredential(openId: "u1", userName: "U1", token: "tk", refreshToken: "rk",
                         issuedAtMs: issuedAtMs, expireSeconds: expire,
                         refreshExpireSeconds: 2_592_000)
    }

    func testTokenRemainingMath() {
        let issued = Int64(Date().timeIntervalSince1970 * 1000)
        let cred = makeCred(issuedAtMs: issued)
        // 刚签发：剩 ~12h（>11h 为准，防测试执行慢的边界）
        XCTAssertGreaterThan(cred.tokenRemainingSeconds(), 11 * 3600)
        // 13 小时前签发：已过期（负数）
        let stale = makeCred(issuedAtMs: issued - 13 * 3600 * 1000)
        XCTAssertLessThan(stale.tokenRemainingSeconds(), 0)
    }

    func testTokenStoreRoundTripAndClear() {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsTokenStore(defaults: defaults)

        XCTAssertNil(store.load())
        let issued = Int64(Date().timeIntervalSince1970 * 1000)
        let cred = makeCred(issuedAtMs: issued)
        store.save(cred)
        XCTAssertEqual(store.load(), cred)
        store.clear()
        XCTAssertNil(store.load())
    }

    // MARK: 错误文案（登录页展示，与安卓同口径）

    func testApiErrorMessages() {
        XCTAssertEqual(ApiError.biz(code: "00012", message: "账号或密码错误").userMessage,
                       "账号或密码错误")
        XCTAssertTrue(ApiError.refreshInvalid.userMessage.contains("重新登录"))
        XCTAssertTrue(ApiError.network("timeout").userMessage.contains("网络"))
    }
}
