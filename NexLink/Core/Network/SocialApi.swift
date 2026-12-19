import Foundation

/// M8：通讯录 / 群组 / 社区频道 / 收藏 / 资料接口。
/// 契约逐条对齐安卓 HttpApi.kt 同名段（字段名/别名/信封语义），禁止自创参数名。
/// 信封：ResultEntity { code, message, body }，code=="00000" 视为成功。
enum SocialApi {

    private static let serverBase = Config.serverBase.absoluteString

    // MARK: - 内部工具

    /// POST 并校验信封 00000（失败抛业务错，message 用服务端原文）
    private static func postOk(_ path: String,
                               _ body: [String: Any],
                               base: String = Config.subscriberBase.absoluteString) async throws {
        let d = try await HttpClient.shared.postBody(path, body: body, base: base)
        try checkEnvelope(d)
    }

    /// GET body 行（body 为对象；空对象视为无数据）
    private static func getRow(_ path: String,
                               base: String = Config.subscriberBase.absoluteString) async throws -> JsonRow {
        let d = try await HttpClient.shared.getBody(path, base: base)
        return try MsgApi.bodyRow(d)
    }

    /// GET body 数组（body 缺省/非数组返回空）
    private static func getArr(_ path: String,
                               base: String = Config.subscriberBase.absoluteString) async throws -> [Any] {
        let d = try await HttpClient.shared.getBody(path, base: base)
        return (try MsgApi.bodyArray(d)).map { $0 as Any }
    }

    private static func checkEnvelope(_ d: Data) throws {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let code = j["code"] as? String else {
            throw ApiError.badResponse("envelope")
        }
        guard code == "00000" else {
            throw ApiError.biz(code: code, message: (j["message"] as? String) ?? "请求失败")
        }
    }

    private static var me: String { ChatEngine.shared.ownerId }

    // MARK: - 用户 / 资料（安卓「用户」段）

    /// POST /open-user/update {userId, name, description, avatar}
    static func updateUser(name: String, description: String, avatar: String) async throws {
        try await postOk("/open-user/update", [
            "userId": me, "name": name, "description": description, "avatar": avatar,
        ])
    }

    /// POST /open-user/change-password {openId, oldPass, newPass}
    static func changePassword(oldPass: String, newPass: String) async throws {
        try await postOk("/open-user/change-password", [
            "openId": me, "oldPass": oldPass, "newPass": newPass,
        ])
    }

    /// GET /open-user/by-phone?phone=（搜索添加好友入口之一）
    static func userByPhone(_ phone: String) async throws -> MsgApi.PeerInfo? {
        try await byOpenIdStyle("/open-user/by-phone?phone=\(MsgApi.urlEnc(phone))")
    }

    /// GET /open-user/by-mail?mail=
    static func userByMail(_ mail: String) async throws -> MsgApi.PeerInfo? {
        try await byOpenIdStyle("/open-user/by-mail?mail=\(MsgApi.urlEnc(mail))")
    }

    private static func byOpenIdStyle(_ path: String) async throws -> MsgApi.PeerInfo? {
        let j = try await getRow(path)
        guard !j.dict.isEmpty else { return nil }
        var p = MsgApi.PeerInfo()
        p.openId = j.str("userId", "accountId", "openId", "id") ?? ""
        p.name = j.str("name", "userName", "nickName") ?? ""
        p.avatar = j.str("avatar") ?? ""
        return p.openId.isEmpty ? nil : p
    }

    /// POST /open-user/top | /untop {type:1单聊/4群/7社区, accountId}
    static func top(_ on: Bool, type: Int, accountId: String) async throws {
        try await postOk(on ? "/open-user/top" : "/open-user/untop",
                         ["type": type, "accountId": accountId])
    }

    /// 免打扰开关（type 1 单聊 key=userId / 7 社区 forumId / 其他群 groupId）
    static func disturb(_ on: Bool, type: Int, id: String) async throws {
        let path: String
        let key: String
        switch type {
        case 1: path = on ? "/open-user/disturb-user" : "/open-user/undisturb-user"; key = "userId"
        case 7: path = on ? "/open-user/disturb-forum" : "/open-user/undisturb-forum"; key = "forumId"
        default: path = on ? "/open-user/disturb-group" : "/open-user/undisturb-group"; key = "groupId"
        }
        try await postOk(path, [key: id])
    }

    // MARK: - 通讯录（安卓「通讯录」段）

    /// POST /address-book/friend/add {userId, friendId, remark, source}
    static func friendAdd(friendId: String, remark: String = "", source: String = "SEARCH") async throws {
        try await postOk("/address-book/friend/add", [
            "userId": me, "friendId": friendId, "remark": remark, "source": source,
        ])
    }

    /// POST /address-book/friend/remove {userId, friendId}
    static func friendRemove(_ friendId: String) async throws {
        try await postOk("/address-book/friend/remove", [
            "userId": me, "friendId": friendId,
        ])
    }

    /// POST /address-book/friend/remark {userId, friendId, remark}
    static func friendRemark(_ friendId: String, _ remark: String) async throws {
        try await postOk("/address-book/friend/remark", [
            "userId": me, "friendId": friendId, "remark": remark,
        ])
    }

    // MARK: - 事件消息（好友申请；⚠️ 同步在 im-server 不在 im-subscriber）

    struct EventMsg {
        var mid: String = ""
        var eventType: Int = 0        // 4 = 好友申请（安卓 FriendRequestsScreen 同口径）
        var status: Int = 0           // 0 待处理
        var senderId: String = ""
        var jsonContent: String = ""  // {reason: ...}
        var createTime: Int64 = 0
    }

    /// POST base=im-server /user-event-msg/sync {userId, pageNo:1, pageSize:50, startTime:0, endTime:now}
    /// → body.userEventMessages[]
    static func eventSync() async throws -> [EventMsg] {
        let d = try await HttpClient.shared.postBody("/user-event-msg/sync", body: [
            "userId": me, "pageNo": 1, "pageSize": 50,
            "startTime": 0, "endTime": Int64(Date().timeIntervalSince1970 * 1000),
        ], base: serverBase)
        let j = try MsgApi.bodyRow(d)
        return parseEventRows((j.rawArr(["userEventMessages"]) as? [Any]) ?? [])
    }

    /// 事件行解析（纯函数，可直测；字段对齐安卓 UserEventMessage 别名）
    static func parseEventRows(_ arr: [Any]) -> [EventMsg] {
        arr.compactMap { (raw: Any) -> EventMsg? in
            guard let d = raw as? [String: Any] else { return nil }
            let r = JsonRow(d)
            let mid = r.str("mid", "id") ?? ""
            guard !mid.isEmpty else { return nil }
            return EventMsg(
                mid: mid,
                eventType: r.int("eventType", "event_type") ?? 0,
                status: r.int("status") ?? 0,
                senderId: r.str("senderId") ?? "",
                jsonContent: r.str("jsonContent", "json_content") ?? "",
                createTime: r.int64("createTime") ?? 0)
        }
    }

    /// 好友申请 = eventType 4 且未处理（status 0）（安卓 FriendRequestsScreen 同口径）
    static func pendingFriendRequests(_ events: [EventMsg]) -> [EventMsg] {
        events.filter { $0.eventType == 4 && $0.status == 0 }
    }

    /// 申请里的 reason 取自 jsonContent.reason（安卓同款解析）
    static func requestReason(_ jsonContent: String) -> String {
        guard let d = jsonContent.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return "" }
        return (o["reason"] as? String) ?? ""
    }

    /// POST /address-book/friend/invite-agree {eventMsgId}
    static func eventAgree(_ eventMsgId: String) async throws {
        try await postOk("/address-book/friend/invite-agree", ["eventMsgId": eventMsgId])
    }

    /// POST /address-book/friend/invite-refuse {eventMsgId}
    static func eventRefuse(_ eventMsgId: String) async throws {
        try await postOk("/address-book/friend/invite-refuse", ["eventMsgId": eventMsgId])
    }

    // MARK: - 群组（安卓「群组」段）

    struct GroupMember {
        var memberId: String = ""
        var name: String = ""       // nickname > memberName > name（安卓 alternate 同口径）
        var avatar: String = ""
        var type: Int = 0           // 2 = 群主
        var manager = false
    }

    struct GroupInfo {
        var groupId: String = ""
        var name: String = ""       // name > groupName
        var avatar: String = ""
        var owner: String = ""
        var notice: String = ""
        var description: String = ""
        var type: Int = 0
        var muteAll = false         // 全员禁言（服务端可能下发 bool/0-1/"true"，安卓 Any? 同款兼容）
        var members: [GroupMember] = []

        /// 群主判断：owner 缺省回落 members 里 type==2 的人
        func ownerId() -> String {
            if !owner.isEmpty { return owner }
            return members.first(where: { $0.type == 2 })?.memberId ?? ""
        }

        /// 纯函数解析（字段别名对齐安卓 GroupInfo/GroupMember @SerializedName）
        static func parse(_ raw: [String: Any]) -> GroupInfo? {
            let r = JsonRow(raw)
            let gid = r.str("groupId", "id") ?? ""
            guard !gid.isEmpty else { return nil }
            var g = GroupInfo()
            g.groupId = gid
            g.name = r.str("name", "groupName") ?? ""
            g.avatar = r.str("avatar") ?? ""
            g.owner = r.str("owner", "creator") ?? ""
            g.notice = r.str("notice") ?? ""
            g.description = r.str("description") ?? ""
            g.type = r.int("type") ?? 0
            if let b = raw["muteAll"] as? Bool { g.muteAll = b }
            else if let n = raw["muteAll"] as? Int { g.muteAll = n != 0 }
            else if let s = raw["muteAll"] as? String { g.muteAll = s == "true" || s == "1" }
            g.members = ((r.rawArr(["members"]) as? [Any]) ?? []).compactMap { (mraw: Any) -> GroupMember? in
                guard let mdict = mraw as? [String: Any] else { return nil }
                let m = JsonRow(mdict)
                let mid = m.str("memberId", "userId") ?? ""
                guard !mid.isEmpty else { return nil }
                var gm = GroupMember()
                gm.memberId = mid
                gm.name = m.str("nickname", "memberName", "name") ?? ""
                gm.avatar = m.str("avatar") ?? ""
                gm.type = m.int("type") ?? 0
                // 服务端 manager 可能下发 bool 或 0/1（安卓 Any? 同款兼容）
                if let b = m.dict["manager"] as? Bool { gm.manager = b }
                else if let n = m.dict["manager"] as? Int { gm.manager = n != 0 }
                else if let s = m.dict["manager"] as? String { gm.manager = s == "true" }
                return gm
            } ?? []
            return g
        }
    }

    /// GET /group/byId?groupId=
    static func groupById(_ groupId: String) async throws -> GroupInfo? {
        let j = try await getRow("/group/byId?groupId=\(MsgApi.urlEnc(groupId))")
        guard !j.dict.isEmpty, let g = GroupInfo.parse(j.dict) else { return nil }
        return g
    }

    /// POST /group/create 建群体（纯函数 golden 可直测，安卓 linkedMapOf 同构）：
    /// members 首位是群主（type 2），creator/owner = members.first
    static func groupCreateBody(name: String, avatar: String,
                                description: String, members: [String]) -> [String: Any] {
        let owner = members.first ?? ""
        return [
            "name": name, "avatar": avatar, "description": description,
            "creator": owner, "owner": owner,
            "members": members.enumerated().map { i, id in
                ["memberId": id, "memberName": "", "type": i == 0 ? 2 : 0] as [String: Any]
            },
        ]
    }

    /// POST /group/create → body GroupInfo
    static func groupCreate(name: String, avatar: String,
                            description: String, members: [String]) async throws -> GroupInfo? {
        let d = try await HttpClient.shared.postBody("/group/create",
            body: groupCreateBody(name: name, avatar: avatar,
                                  description: description, members: members))
        try checkEnvelope(d)
        let j = try MsgApi.bodyRow(d)
        return GroupInfo.parse(j.dict)
    }

    /// POST /group/invite → (pendingMembers, rejectedMembers)（元素取 memberId|userId）
    static func groupInvite(operator op: String, groupId: String,
                            memberIds: [String]) async throws -> (pending: [String], rejected: [String]) {
        let d = try await HttpClient.shared.postBody("/group/invite", body: [
            "operator": op, "groupId": groupId,
            "teamMembers": memberIds.map { ["memberId": $0, "memberName": "", "type": 0] as [String: Any] },
        ])
        try checkEnvelope(d)
        let j = try MsgApi.bodyRow(d)
        let pending: [String] = ((j.rawArr(["pendingMembers"]) as? [Any]) ?? []).compactMap { (raw: Any) -> String? in
            guard let d = raw as? [String: Any] else { return nil }
            return JsonRow(d).str("memberId", "userId")
        }
        let rejected: [String] = ((j.rawArr(["rejectedMembers"]) as? [Any]) ?? []).compactMap { (raw: Any) -> String? in
            guard let d = raw as? [String: Any] else { return nil }
            return JsonRow(d).str("memberId", "userId")
        }
        return (pending, rejected)
    }

    /// POST /group/rmv-member {operator, groupId, uidList:[uid]}
    static func groupRemoveMember(operator op: String, groupId: String, uid: String) async throws {
        try await postOk("/group/rmv-member", [
            "operator": op, "groupId": groupId, "uidList": [uid],
        ])
    }

    /// POST /group/quit {groupId, uid}
    static func groupQuit(groupId: String, uid: String) async throws {
        try await postOk("/group/quit", ["groupId": groupId, "uid": uid])
    }

    /// POST /group/dismiss {groupId, operator}
    static func groupDismiss(groupId: String, operator op: String) async throws {
        try await postOk("/group/dismiss", ["groupId": groupId, "operator": op])
    }

    /// POST /group/modify（全量四字段，安卓 groupModify 同款：未改字段用现值回填）
    static func groupModify(operator op: String, groupId: String, type: Int,
                            name: String, avatar: String,
                            notice: String, description: String) async throws {
        try await postOk("/group/modify", [
            "operator": op, "groupId": groupId, "type": type,
            "name": name, "avatar": avatar,
            "notice": notice, "description": description,
        ])
    }

    /// POST /group/notice {operator, groupId, notice}
    static func groupNotice(operator op: String, groupId: String, notice: String) async throws {
        try await postOk("/group/notice", [
            "operator": op, "groupId": groupId, "notice": notice,
        ])
    }

    /// POST /group/set-manager {operator, groupId, groupMember:{memberId, manager}}
    static func groupSetManager(operator op: String, groupId: String,
                                memberId: String, _ manager: Bool) async throws {
        try await postOk("/group/set-manager", [
            "operator": op, "groupId": groupId,
            "groupMember": ["memberId": memberId, "manager": manager],
        ])
    }

    /// POST /group/transfer {operator, groupId, newOwner}
    static func groupTransfer(operator op: String, groupId: String, newOwner: String) async throws {
        try await postOk("/group/transfer", [
            "operator": op, "groupId": groupId, "newOwner": newOwner,
        ])
    }

    // MARK: - 群二维码 / 禁言 / 群昵称（契约对齐安卓 HttpApi.groupQrCode/groupMute/groupMemberNickname）

    /// 群二维码：服务端只给内容串（teamtalk://group/join?groupId=xxx&t=yyy），客户端自行渲染
    struct GroupQr {
        var groupId = ""
        var groupName = ""
        var qrContent = ""
        var expireSeconds: Int64 = 0

        static func parse(_ raw: [String: Any]) -> GroupQr? {
            let r = JsonRow(raw)
            let gid = r.str("groupId") ?? ""
            guard !gid.isEmpty else { return nil }
            var q = GroupQr()
            q.groupId = gid
            q.groupName = r.str("groupName") ?? ""
            q.qrContent = r.str("qrContent") ?? ""
            q.expireSeconds = r.int64("expireSeconds") ?? 0
            return q
        }
    }

    /// POST /group/qrcode {operator, groupId} → body GroupQrCodeRsp
    static func groupQrCode(groupId: String) async throws -> GroupQr {
        let d = try await HttpClient.shared.postBody("/group/qrcode", body: [
            "operator": me, "groupId": groupId,
        ])
        try checkEnvelope(d)
        let j = try MsgApi.bodyRow(d)
        guard let q = GroupQr.parse(j.dict) else { throw ApiError.badResponse("qrcode body") }
        return q
    }

    /// 二维码内容串解析（安卓 ScanScreen 同款契约）：teamtalk://group/join?groupId=xxx&t=yyy
    static func parseQrContent(_ s: String) -> (groupId: String, sign: String)? {
        guard s.hasPrefix("teamtalk://group/join?") else { return nil }
        let query = s.dropFirst("teamtalk://group/join?".count)
        var gid = ""
        var sign = ""
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "groupId": gid = String(kv[1])
            case "t": sign = String(kv[1])
            default: break
            }
        }
        return gid.isEmpty ? nil : (gid, sign)
    }

    /// POST /group/mute {operator, groupId, muteAll}（全员禁言开关；群主/管理员）
    static func groupMuteAll(groupId: String, _ on: Bool) async throws {
        try await postOk("/group/mute", [
            "operator": me, "groupId": groupId, "muteAll": on,
        ])
    }

    /// POST /group/mute-member {operator, groupId, memberIds, muteSeconds}
    /// 秒数 <=0 视为解除禁言（服务端同语义）
    static func groupMuteMembers(groupId: String, memberIds: [String], seconds: Int64) async throws {
        try await postOk("/group/mute-member", [
            "operator": me, "groupId": groupId,
            "memberIds": memberIds, "muteSeconds": seconds,
        ])
    }

    /// POST /group/member-nickname {operator, groupId, memberId, nickname}
    /// memberId 传空串 = 改自己；nickname 空串 = 清除昵称恢复用户名
    static func groupMemberNickname(groupId: String, memberId: String, nickname: String) async throws {
        try await postOk("/group/member-nickname", [
            "operator": me, "groupId": groupId,
            "memberId": memberId, "nickname": nickname,
        ])
    }

    // MARK: - 社区频道（安卓「社区（/forum/*）」段；论坛发现入口 MsgApi.userForumMaps 已有）

    struct ForumChannel {
        var topicId: String = ""
        var forumId: String = ""
        var name: String = ""        // name > topicName
        var sessionId: String = ""   // sessionId > conversationId（消息列表对应会话）
        var memberCount: Int = 0
        var joined = false

        static func parse(_ raw: Any, forumId: String) -> ForumChannel? {
            guard let d = raw as? [String: Any] else { return nil }
            let r = JsonRow(d)
            let tid = r.str("topicId", "channelId") ?? ""
            guard !tid.isEmpty else { return nil }
            var c = ForumChannel()
            c.topicId = tid
            c.forumId = forumId
            c.name = r.str("name", "topicName") ?? ""
            c.sessionId = r.str("sessionId", "conversationId") ?? ""
            c.memberCount = r.int("memberCount") ?? 0
            c.joined = (r.int("joined", "isJoin") ?? 0) != 0
            return c
        }
    }

    /// GET /forum/by-id?forumId=（社区名以服务端为准，安卓 forumById 同款注释）
    struct ForumInfo {
        var forumId = ""
        var name = ""
        var avatar = ""
    }

    static func forumById(_ forumId: String) async throws -> ForumInfo? {
        let j = try await getRow("/forum/by-id?forumId=\(MsgApi.urlEnc(forumId))")
        guard !j.dict.isEmpty else { return nil }
        var f = ForumInfo()
        f.forumId = j.str("forumId") ?? ""
        f.name = j.str("name", "forumName") ?? ""
        f.avatar = j.str("avatar") ?? ""
        return f.forumId.isEmpty ? nil : f
    }

    /// GET /forum/topic/list?forumId=（论坛全部频道）
    static func forumTopics(_ forumId: String) async throws -> [ForumChannel] {
        let arr = try await getArr("/forum/topic/list?forumId=\(MsgApi.urlEnc(forumId))")
        return arr.compactMap { ForumChannel.parse($0, forumId: forumId) }
    }

    /// GET /forum/topic/mine?forumId=（我已加入的频道）
    static func forumMyTopics(_ forumId: String) async throws -> [ForumChannel] {
        let arr = try await getArr("/forum/topic/mine?forumId=\(MsgApi.urlEnc(forumId))")
        return arr.compactMap { ForumChannel.parse($0, forumId: forumId) }
    }

    /// POST /forum/topic/join {topicId}
    static func forumJoin(_ topicId: String) async throws {
        try await postOk("/forum/topic/join", ["topicId": topicId])
    }

    /// POST /forum/topic/quit {topicId}
    static func forumQuit(_ topicId: String) async throws {
        try await postOk("/forum/topic/quit", ["topicId": topicId])
    }

    // MARK: - 收藏（安卓「收藏（/favorite/*）」段）

    struct FavoriteItem {
        var mid = ""
        var sid = ""
        var conversationId = ""
        var chatType = 0
        var contentType = 0
        var senderId = ""
        var senderName = ""
        var textContent = ""
        var sendTime: Int64 = 0

        static func parse(_ raw: Any) -> FavoriteItem? {
            guard let d = raw as? [String: Any] else { return nil }
            let r = JsonRow(d)
            let mid = r.str("mid") ?? ""
            guard !mid.isEmpty else { return nil }
            var f = FavoriteItem()
            f.mid = mid
            f.sid = r.str("sid") ?? ""
            f.conversationId = r.str("conversationId") ?? ""
            f.chatType = r.int("chatType") ?? 0
            f.contentType = r.int("contentType") ?? 0
            f.senderId = r.str("senderId") ?? ""
            f.senderName = r.str("senderName") ?? ""
            f.textContent = r.str("textContent") ?? ""
            f.sendTime = r.int64("sendTime", "createTime") ?? 0
            return f
        }

        /// 列表摘要（正文缺省时用 contentType 兜底文案）
        func summary() -> String {
            if !textContent.isEmpty { return textContent }
            switch contentType {
            case 1: return "[图片]"
            case 2: return "[语音]"
            case 3: return "[视频]"
            case 4: return "[文件]"
            default: return "[消息]"
            }
        }
    }

    /// POST /favorite/add {userId, sid, mid}
    static func favoriteAdd(sid: String, mid: String = "") async throws {
        try await postOk("/favorite/add", ["userId": me, "sid": sid, "mid": mid])
    }

    /// POST /favorite/list {userId, keyword, pageNo, pageSize} → body.list[]
    static func favoriteList(keyword: String = "", pageNo: Int = 1,
                             pageSize: Int = 20) async throws -> [FavoriteItem] {
        let d = try await HttpClient.shared.postBody("/favorite/list", body: [
            "userId": me, "keyword": keyword,
            "pageNo": pageNo, "pageSize": pageSize,
        ])
        let j = try MsgApi.bodyRow(d)
        return ((j.rawArr(["list"]) as? [Any]) ?? []).compactMap { FavoriteItem.parse($0) }
    }

    /// POST /favorite/remove {userId, mid}
    static func favoriteRemove(_ mid: String) async throws {
        try await postOk("/favorite/remove", ["userId": me, "mid": mid])
    }
}
