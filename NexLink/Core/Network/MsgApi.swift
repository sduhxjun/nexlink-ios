import Foundation

/// 声网进频道凭据（/rtc/token；测试模式 token 为空，客户端免 token 进频道——安卓 RtcCredential 同款）
struct RtcCredential {
    var appId = ""
    var token = ""
    var uid = ""
    var testMode = false
}

/// 消息同步接口（M2，对齐安卓 `net/HttpApi.kt` 消息段）。
/// 注意基址：消息类在 /im-server，资料/偏好/好友类在 /im-subscriber。
enum MsgApi {

    private static let serverBase = Config.serverBase.absoluteString
    private static let subBase = Config.subscriberBase.absoluteString

    /// 安卓 postOk/getOk 同语义：解信封，非 00000 抛错，返回 body 的 JsonRow。
    /// （M1 踩坑存档：直接在信封上解析业务字段会全错——安卓返回的是 body）
    /// M8 起放开为 internal：SocialApi 等新 API 层复用同一信封语义。
    static func bodyRow(_ data: Data) throws -> JsonRow {
        guard let env = JsonRow(data) else { throw ApiError.badResponse("bad json envelope") }
        guard env.str("code") == "00000" else {
            throw ApiError.biz(code: env.str("code") ?? "?????",
                               message: env.str("message") ?? "请求失败")
        }
        if let o = env.raw("body") as? [String: Any] { return JsonRow(o) }
        return JsonRow([:])
    }

    /// body 为数组形态
    static func bodyArray(_ data: Data) throws -> [[String: Any]] {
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

    // MARK: - 发送 / 撤回 / 删除（M3，对齐安卓 HttpApi.restSend + withdraw/delete）

    /// REST 发送 body 组装（纯函数，L0 可测；逐行对齐安卓 HttpApi.restSend 645-684 行）。
    /// textContent 走 JSON 对象；富媒体走 Base64 proto（服务端 fastjson 只认 Base64 串）。
    static func restSendBody(_ e: MessageEntity) -> [String: Any] {
        var body: [String: Any] = [
            "chatType": e.chatType,
            "contentType": e.contentType,
            "senderId": e.senderId,
            "senderType": 1,
            "receiverId": e.receiverId,
            "receiverType": e.receiverType,
            "contextId": e.contextId,
        ]
        if !e.topicId.isEmpty { body["topicId"] = e.topicId }
        if !e.citeMessageId.isEmpty { body["citeMessageId"] = e.citeMessageId }
        if !e.citeContent.isEmpty { body["citeContent"] = e.citeContent }
        switch e.contentType {
        case Messages.T_IMAGE:
            body["imageContent"] = Messages.b64(encodeStrs([(1, e.mediaUrl), (4, e.mediaName), (5, e.mediaSize)]))
        case Messages.T_VOICE:
            body["voiceContent"] = Messages.b64(encodeStrs([(1, e.mediaUrl), (2, e.duration), (3, e.mediaSize)]))
        case Messages.T_VIDEO:
            var w = Pb.Writer()
            w.str(1, e.mediaUrl); w.str(2, e.thumbUrl); w.str(3, e.mediaName); w.str(4, e.mediaSize)
            if !e.miniThumbUrl.isEmpty {
                w.str(5, "{\"miniThumbUrl\":\"\(jsonEsc(e.miniThumbUrl))\"}")
            }
            body["videoContent"] = Messages.b64(w.toBytes())
        case Messages.T_FILE:
            body["fileContent"] = Messages.b64(encodeStrs([(1, e.mediaUrl), (2, e.mediaName), (3, e.mediaSize)]))
        case Messages.T_FACE:
            body["faceContent"] = Messages.b64(encodeStrs([(1, e.faceName)]))
        case Messages.T_GEO:
            body["geoContent"] = Messages.b64(encodeStrs([(1, e.locTitle), (2, e.locDesc), (3, e.lat), (4, e.lng)]))
        case Messages.T_VOIP:
            // 通话记录：Base64 voipContent proto（字段 1-5 对齐安卓 encodeVoip），jsonContent 兜底
            let v = MsgCodec.voipFromJson(e.jsonContent)
            var w = Pb.Writer()
            w.str(1, v.callType); w.str(2, v.callStatus); w.str(3, v.callTime)
            w.str(4, v.callDuration); w.str(5, v.callResult)
            body["voipContent"] = Messages.b64(w.toBytes())
        default:
            let atUsers: [String] = {
                guard let d = e.atUsers.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: d) as? [String] else { return [] }
                return arr
            }()
            body["textContent"] = ["text": e.text, "msgAtUsers": atUsers]
        }
        if !e.jsonContent.isEmpty { body["jsonContent"] = e.jsonContent }
        return body
    }

    /// POST /im-server/session-chat-msg/send（WS 断连时的兜底通道）
    static func restSend(_ e: MessageEntity) async throws {
        let d = try await HttpClient.shared.postBody("/session-chat-msg/send",
                                                     body: restSendBody(e), base: serverBase)
        _ = try bodyRow(d)   // 信封非 00000 抛错
    }

    /// POST /im-server/session-chat-msg/withdraw
    static func withdrawMsg(userId: String, sid: String) async throws {
        let d = try await HttpClient.shared.postBody("/session-chat-msg/withdraw", body: [
            "userId": userId, "sid": sid,
        ], base: serverBase)
        _ = try bodyRow(d)
    }

    /// POST /im-server/session-chat-msg/delete
    static func deleteMsg(userId: String, sid: String) async throws {
        let d = try await HttpClient.shared.postBody("/session-chat-msg/delete", body: [
            "userId": userId, "sid": sid,
        ], base: serverBase)
        _ = try bodyRow(d)
    }

    // MARK: - RTC（M5：/im-subscriber/rtc/token，对齐安卓 HttpApi.rtcToken；测试模式 token 为空）

    static func rtcToken(_ channelName: String) async throws -> RtcCredential {
        let d = try await HttpClient.shared.postBody(
            "/rtc/token", body: ["channelName": channelName], base: subBase)
        return try parseRtcCredential(d)
    }

    /// 信封 body 解析（独立函数：L0 测试直喂样本不打网络）
    static func parseRtcCredential(_ data: Data) throws -> RtcCredential {
        let row = try bodyRow(data)
        var c = RtcCredential()
        c.appId = row.str("appId") ?? ""
        c.token = row.str("token") ?? ""
        c.uid = row.str("uid") ?? ""
        // testMode 可能是 boolean true 或字符串 "true"（安卓 gson 反序列化两种都吃）
        let tm = row.int("testMode") ?? 0
        c.testMode = tm != 0 || (row.str("testMode") ?? "") == "true"
        return c
    }

    // MARK: - 文件上传（M4，对齐安卓 HttpApi.upload：multipart /file/upload → body.url）

    static func upload(_ data: Data, name: String, mime: String) async throws -> String {
        let boundary = "nexlink.\(UUID().uuidString)"
        let body = Multipart.body(boundary: boundary, field: "file",
                                  filename: name, mime: mime, data: data)
        let d = try await HttpClient.shared.postMultipart(
            "/file/upload", contentType: Multipart.contentType(boundary), body: body, base: serverBase)
        return try parseUpload(d)
    }

    /// 信封 body.url 解析（独立函数：L0 测试直接喂信封样本，不打网络）
    static func parseUpload(_ data: Data) throws -> String {
        let row = try bodyRow(data)
        return row.str("url") ?? ""
    }

    // MARK: - proto 短编码助手（对齐安卓 HttpApi encodeStrs 系列）

    private static func encodeStrs(_ pairs: [(Int, String)]) -> Data {
        var w = Pb.Writer()
        for (f, s) in pairs { w.str(f, s) }
        return w.toBytes()
    }

    private static func jsonEsc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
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
