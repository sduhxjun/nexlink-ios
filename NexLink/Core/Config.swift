import Foundation

/// 服务端端点与常量（M1）。
/// 生产为 43 机 im-subscriber（nginx 443 → 127.0.0.1:8083），与安卓 AppConfig 对齐。
enum Config {
    /// 登录/业务 REST 基址（im-subscriber）
    static let subscriberBase = URL(string: "https://sumik.com.cn/im-subscriber")!
    /// im-server 基址（消息同步类接口，M2 用）
    static let serverBase = URL(string: "https://sumik.com.cn/im-server")!
    /// im-mcp 基址（NexLinkBot AI 问答，M6 用；对齐安卓 AppConfig.mcpBase）
    static let mcpBase = "https://sumik.com.cn/im-mcp"

    /// iOS 端固定 clientType（服务端多端互踢按 appId:clientType 精确投递）
    static let clientType = "MOBILE"
    /// 鉴权走 Cookie `_a`（勿 Bearer——与 PC/安卓同口径）
    static let authCookieName = "_a"
    /// 应用 ID（WS 握手参数，与安卓 AppConfig.APP_ID 一致）
    static let appId = "imchat"
    /// 客户端版本（WS 握手参数）
    static let clientVersion = "1.0.0"

    /// WebSocket 握手地址：https → wss（对齐安卓 AppConfig.wsUrl）
    static var wsUrl: String {
        "wss://" + "sumik.com.cn" + "/team-talk/handshake"
    }

    /// token 有效期 12h；refreshToken 30 天（服务端下发为准，此处仅作兜底提示）
    static let tokenExpireFallback: TimeInterval = 43200
    static let refreshExpireFallback: TimeInterval = 2_592_000
}

/// ResultEntity 信封（服务端统一返回 {code, message, body, total}）。
/// code=="00000" 为成功；错误码语义：00012 密码错误(401)、00015 refreshToken 失效(400)。
struct ApiEnvelope<T: Decodable>: Decodable {
    let code: String
    let message: String?
    let body: T?
    let total: Int?

    var isOK: Bool { code == "00000" }
}

enum ApiError: Error, Equatable {
    /// 密码错误等业务失败（携带服务端错误码与文案）
    case biz(code: String, message: String)
    /// refreshToken 已失效/被轮换（00015）——需要重新走密码登录
    case refreshInvalid
    /// 网络层失败（连接不上、超时）——保持登录态离线恢复，不清 token
    case network(String)
    /// 响应结构不符合契约
    case badResponse(String)

    var userMessage: String {
        switch self {
        case .biz(_, let m): return m
        case .refreshInvalid: return "登录已过期，请重新登录"
        case .network: return "网络不可用，请稍后重试"
        case .badResponse(let s): return "服务异常：\(s)"
        }
    }
}
