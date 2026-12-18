import Foundation

/// 消息同步接口（M2，对齐安卓 `net/HttpApi.kt` 消息段）。
/// 注意基址：消息类在 /im-server，资料/偏好/好友类在 /im-subscriber。
enum MsgApi {

    private static let serverBase = Config.serverBase.absoluteString
    private static let subBase = Config.subscriberBase.absoluteString

    /// 安卓 postOk/getOk 同语义：解信封，非 00000 抛错，返回 body 的 JsonRow。
    /// （M1 踩坑存档：直接在信封上解析业务字段会全错——安卓返回的是 body）
    private static func bodyRow(_ data: Data) throws -> JsonRow {
        guard let env = JsonRow(data) else { throw ApiError.badResponse("bad json envelope") }
        guard env.str("code") == "00000" else {
            throw ApiError.biz(code: env.str("code") ?? "?????",
                               message: env.str("message") ?? "请求失败")
        }
        if let o = env.raw("body") as? [String: Any] { return JsonRow(o) }
        return JsonRow([:])
    }

    /// body 为数组形态
    private static func bodyArray(_ data: Data) throws -> [[String: Any]] {
        guard let env = JsonRow(data) else { throw ApiError.badResponse("bad json envelope") }
        guard env.str("code") == "00000" else {
            throw ApiError.biz(code: env.str("code") ?? "?????",
                               message: env.str("message") ?? "请求失败")
        }
        return (env.raw("body") as? [[String: Any]]) ?? []
    }

    // MARK: - 写扩散（P2P/群 per-user 流）

    /// POST /im-server/user-chat-msg/sync {userId, startSeq, startTime:0, pageNo:0, pageSize}
    static func userSync(userId: String, startSeq: String, pageSize: Int = 200) async throws -> MsgPage {
        let d = try await HttpClient.shared.postBody("/user-chat-msg/sync", body: [
            "userId": userId, "startSeq": startSeq, "startTime": 0,
            "pageNo": 0, "pageSize": pageSize,
        ], base: serverBase)
        return MsgPage(try bodyRow(d))
    }

    /// POST /im-server/user-chat-msg/status-sync（状态对账专用通道）
    static func statusSync(userId: String, cursorTime: Int64, cursorSeq: Int64,
                           pageSize: Int = 200) async throws -> StatusSyncPage {
        let d = try await HttpClient.shared.postBody("/user-chat-msg/status-sync", body: [
            "userId": userId, "cursorTime": cursorTime, "cursorSeq": cursorSeq,
            "pageSize": pageSize,
        ], base: serverBase)
        return StatusSyncPage(try bodyRow(d))
    }

    // MARK: - 会话级读扩散（群/社区）

    /// POST /im-server/session-chat-msg/by-seq {userId, conversationId, startSeq, endSeq:"0", ...}
    static func sessionBySeq(userId: String, conversationId: String, startSeq: Int64,
                             topicId: String? = nil, pageSize: Int = 200) async throws -> MsgPage {
        var body: [String: Any] = [
            "userId": userId, "conversationId": conversationId,
            "startSeq": String(startSeq), "endSeq": "0",
            "pageNo": 0, "pageSize": pageSize,
        ]
        if let topicId, !topicId.isEmpty { body["topicId"] = topicId }
        let d = try await HttpClient.shared.postBody("/session-chat-msg/by-seq", body: body, base: serverBase)
        return MsgPage(try bodyRow(d))
    }

    // MARK: - 未读与已读

    /// POST /im-server/user-chat-msg/unread-count {ownerId, conversationId}
    static func unreadCount(ownerId: String, conversationId: String) async throws -> Int64 {
        let d = try await HttpClient.shared.postBody("/user-chat-msg/unread-count", body: [
            "ownerId": ownerId, "conversationId": conversationId,
        ], base: serverBase)
        return try bodyRow(d).int64("unreadCount") ?? 0
    }

    /// POST /im-server/user-chat-msg/conversation-read（用户级已读上报，字段必须是 ownerId！）
    static func conversationReadUser(ownerId: String, conversationId: String) async throws {
        _ = try await HttpClient.shared.postBody("/user-chat-msg/conversation-read", body: [
            "ownerId": ownerId, "conversationId": conversationId,
        ], base: serverBase)
    }

    /// POST /im-server/session-chat-msg/conversation-read（社区级已读；非社区服务端 no-op）
    static func conversationReadSession(userId: String, conversationId: String) async throws {
        _ = try await HttpClient.shared.postBody("/session-chat-msg/conversation-read", body: [
            "userId": userId, "conversationId": conversationId,
        ], base: serverBase)
    }

    // MARK: - 社区发现

    struct ForumMapItem {
        var forumId: String?
        var readSeq: Int64 = 0
        var joinTime: Int64?
    }

    /// POST /im-server/user-forum-map/list（社区会话的唯一入口，与 PC startForumListSync 同源）
    static func userForumMaps(userId: String) async throws -> [ForumMapItem] {
        let d = try await HttpClient.shared.postBody("/user-forum-map/list", body: [
            "userId": userId,
        ], base: serverBase)
        let arr = try bodyArray(d)
        return arr.map { j in
            let r = JsonRow(j)
            var it = ForumMapItem()
            it.forumId = r.str("forumId")
            it.readSeq = r.int64("readSeq") ?? 0
            it.joinTime = r.int64("joinTime")
            return it
        }
    }

    // MARK: - 资料 / 偏好（im-subscriber）

    struct PeerInfo {
        var openId: String = ""
        var name: String = ""
        var avatar: String = ""
    }

    /// GET /open-user/by-open-id?openId=...（返回 body 直解，无资料返回 nil）
    static func userByOpenId(_ openId: String) async throws -> PeerInfo? {
        let d = try await HttpClient.shared.getBody("/open-user/by-open-id?openId=\(urlEnc(openId))")
        let j = try bodyRow(d)
        guard !(j.dict.isEmpty) else { return nil }
        var p = PeerInfo()
        p.openId = j.str("userId", "openId", "id") ?? ""
        p.name = j.str("name", "userName") ?? ""
        p.avatar = j.str("avatar") ?? ""
        return p
    }

    struct FriendItem {
        var openId: String = ""
        var name: String = ""
        var avatar: String = ""
    }

    /// GET /address-book/friend/list
    static func friendList() async throws -> [FriendItem] {
        let arr = try bodyArray(try await HttpClient.shared.getBody("/address-book/friend/list"))
        return arr.map { raw in
            let j = JsonRow(raw)
            return FriendItem(
                openId: j.str("userId", "openId", "friendId", "id") ?? "",
                name: j.str("name", "userName") ?? "",
                avatar: j.str("avatar") ?? "")
        }
    }

    struct ServerPrefs {
        var topTypes: [String: Int] = [:]          // accountId → 1/4/7
        var userDisturb: Set<String> = []
        var groupDisturb: Set<String> = []
        var forumDisturb: Set<String> = []
    }

    /// GET /open-user/current（本人 ImUser，含 topList / 三个免打扰列表——多端一致权威源）
    static func serverPrefs() async throws -> ServerPrefs {
        let d = try await HttpClient.shared.getBody("/open-user/current")
        var p = ServerPrefs()
        let j = try bodyRow(d)
        if let tops = j.raw("topList") as? [[String: Any]] {
            for t in tops {
                let tj = JsonRow(t)
                if let aid = tj.str("accountId") {
                    p.topTypes[aid] = tj.int("type") ?? 0
                }
            }
        }
        func ids(_ names: [String]) -> Set<String> {
            Set((j.rawArr(names) as? [Any])?.compactMap { el -> String? in
                if let s = el as? String { return s }
                if let n = el as? NSNumber { return n.stringValue }
                return nil
            } ?? [])
        }
        p.userDisturb = ids(["userDisturbList"])
        p.groupDisturb = ids(["groupDisturbList"])
        p.forumDisturb = ids(["forumDisturbList"])
        return p
    }

    static func urlEnc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }
}
