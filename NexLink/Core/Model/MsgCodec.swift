import Foundation

// REST 消息行解析（对齐安卓 `net/ApiModels.kt` MsgRow + `repo/MsgCodec.kt`）。
// 服务端 UserChatMessage/SessionChatMessage 双形态：键名 camelCase/snake_case 并存、
// 布尔标志可能是 Boolean/0-1 数字/字符串 —— 全部按可空弱类型处理。

/// 宽松取值助手（对应安卓 J.s/J.l/J.i + gson alternate 键名）
struct JsonRow {
    let dict: [String: Any]

    init?(_ data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data),
              let d = o as? [String: Any] else { return nil }
        dict = d
    }
    init(_ dict: [String: Any]) { self.dict = dict }

    /// 依次尝试多个键名（首个非 NSNull 且存在的键）
    func rawArr(_ names: [String]) -> Any? {
        for n in names {
            if let v = dict[n], !(v is NSNull) { return v }
        }
        return nil
    }

    func raw(_ names: String...) -> Any? { rawArr(names) }

    func str(_ names: String...) -> String? {
        guard let v = rawArr(names) else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    func int64(_ names: String...) -> Int64? {
        guard let v = rawArr(names) else { return nil }
        if let n = v as? NSNumber { return n.int64Value }
        if let s = v as? String { return Int64(s) }
        return nil
    }

    func int(_ names: String...) -> Int? {
        guard let v = int64Arr(names) else { return nil }
        return Int(v)
    }

    func int64Arr(_ names: [String]) -> Int64? {
        guard let v = rawArr(names) else { return nil }
        if let n = v as? NSNumber { return n.int64Value }
        if let s = v as? String { return Int64(s) }
        return nil
    }

    /// 布尔标志三形态兼容（Boolean / 0-1 数字 / "true"/"1" 字符串）——MsgCodec.truthy 同口径
    func truthy(_ names: String...) -> Bool {
        guard let v = rawArr(names) else { return false }
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.intValue != 0 }
        if let s = v as? String { return s == "true" || s == "1" }
        return false
    }
}

/// REST 消息行（UserChatMessage / SessionChatMessage 双形态）
struct MsgRow {
    var mid: String?      // _id / mid / id
    var sid: String?      // sid / msgId
    var userId: String?   // userId / ownerId
    var userSeq: String?  // userSeq / user_seq
    var sequence: String?
    var sendTime: Int64?
    var conversationId: String?
    var topicId: String?
    var chatType: Int?
    var senderId: String?
    var senderName: String?
    var senderType: Int?
    var receiverId: String?
    var receiverType: Int?
    var contextId: String?
    var contentType: Int?
    var textContent: Any?        // Base64 字符串 或 {"text":..,"msgAtUsers":[..]}
    var imageContent: String?
    var voiceContent: String?
    var videoContent: String?
    var fileContent: String?
    var faceContent: String?
    var geoContent: String?
    var cardContent: String?
    var htmlContent: String?
    var voipContent: String?
    var mergeContent: Any?
    var jsonContent: String?
    var citeMessageId: String?
    var citeContent: String?
    var withdrawFlag: Bool
    var deleteFlag: Bool
    var readFlag: Bool
    var updateTime: Int64?

    init(_ j: JsonRow) {
        mid = j.str("_id", "mid", "id")
        sid = j.str("sid", "msgId")
        userId = j.str("userId", "ownerId")
        userSeq = j.str("userSeq", "user_seq")
        sequence = j.str("sequence")
        sendTime = j.int64("sendTime", "send_time")
        conversationId = j.str("conversationId", "conversation_id")
        topicId = j.str("topicId")
        chatType = j.int("chatType", "chat_type")
        senderId = j.str("senderId", "sender_id")
        senderName = j.str("senderName", "sender_name")
        senderType = j.int("senderType", "sender_type")
        receiverId = j.str("receiverId", "receiver_id")
        receiverType = j.int("receiverType", "receiver_type")
        contextId = j.str("contextId", "context_id")
        contentType = j.int("contentType", "content_type")
        textContent = j.raw("textContent")
        imageContent = j.str("imageContent", "image_content")
        voiceContent = j.str("voiceContent", "voice_content")
        videoContent = j.str("videoContent", "video_content")
        fileContent = j.str("fileContent", "file_content")
        faceContent = j.str("faceContent", "face_content")
        geoContent = j.str("geoContent", "geo_content")
        cardContent = j.str("cardContent")
        htmlContent = j.str("htmlContent")
        voipContent = j.str("voipContent", "voip_content")
        mergeContent = j.raw("mergeContent")
        jsonContent = j.str("jsonContent")
        citeMessageId = j.str("citeMessageId", "cite_message_id")
        citeContent = j.str("citeContent")
        withdrawFlag = j.truthy("withdrawFlag", "withdraw_flag")
        deleteFlag = j.truthy("deleteFlag", "delete_flag")
        readFlag = j.truthy("readFlag", "read_flag")
        updateTime = j.int64("updateTime")
    }
}

/// MsgPage（/user-chat-msg/sync 与 /session-chat-msg/by-seq 共用）
struct MsgPage {
    var msgList: [MsgRow] = []
    var hasMore: Bool = false
    var nextSeq: String? = nil
    var nextTime: Int64? = nil
    var totalCount: Int64? = nil

    init(_ j: JsonRow) {
        if let arr = j.raw("msgList") as? [[String: Any]] {
            msgList = arr.map { MsgRow(JsonRow($0)) }
        }
        hasMore = j.truthy("hasMore")
        nextSeq = j.str("nextSeq")
        nextTime = j.int64("nextTime")
        totalCount = j.int64("totalCount")
    }
}

/// /user-chat-msg/status-sync 响应：轻量状态行（复用 MsgRow 解析）
struct StatusSyncPage {
    var msgList: [MsgRow] = []
    var hasMore: Bool = false
    var nextTime: Int64? = nil
    var nextSeq: Int64? = nil

    init(_ j: JsonRow) {
        if let arr = j.raw("msgList") as? [[String: Any]] {
            msgList = arr.map { MsgRow(JsonRow($0)) }
        }
        hasMore = j.truthy("hasMore")
        nextTime = j.int64("nextTime")
        nextSeq = j.int64("nextSeq")
    }
}

/// 行/帧 → 本地实体 + 会话摘要（逐行移植安卓 MsgCodec.kt）
enum MsgCodec {

    static func convTypeOf(_ chatType: Int) -> Int {
        switch chatType {
        case Messages.CHAT_P2G: return ConvType.GROUP
        case Messages.CHAT_FORUM: return ConvType.FORUM
        default: return ConvType.P2P
        }
    }

    // MARK: - P2P 会话 id（跨端契约：Java String.hashCode 拼接）

    /// p2p:{abs(hash(a))}:{abs(hash(b))}（哈希值降序）。
    /// **必须与 Java `String.hashCode` 逐位一致**（Int32 溢出环绕 + 31 进制多项式），
    /// 与安卓 MsgCodec.p2pConversationId / 服务端会话 id 对齐；abs 处理 Int32.min 同 Java/Kotlin（保持原值）。
    static func p2pConversationId(_ a: String, _ b: String) -> String {
        let h1 = absJava(javaHashCode(a))
        let h2 = absJava(javaHashCode(b))
        return h1 >= h2 ? "p2p:\(h1):\(h2)" : "p2p:\(h2):\(h1)"
    }

    /// Java `String.hashCode`：h = 31*h + char（UTF-16 code unit，Int32 溢出环绕）
    static func javaHashCode(_ s: String) -> Int32 {
        var h: Int32 = 0
        for u in s.utf16 {
            h = h &* 31 &+ Int32(u)
        }
        return h
    }

    /// kotlin.math.abs 语义：Int32.min 保持原值（不崩溃不翻转）
    private static func absJava(_ v: Int32) -> Int32 {
        v == Int32.min ? Int32.min : (v < 0 ? -v : v)
    }

    /// REST 消息行 → 本地实体；ownerId 用于判定方向
    static func fromRow(_ row: MsgRow, ownerId: String) -> MessageEntity? {
        guard let conv = row.conversationId, let contentType = row.contentType else { return nil }
        let senderId = row.senderId ?? ""
        let isMine = senderId == ownerId
        var e = MessageEntity(
            sid: row.sid ?? "",
            contextId: row.contextId ?? "",
            conversationId: conv,
            topicId: row.topicId ?? "",
            chatType: row.chatType ?? Messages.CHAT_P2P,
            senderId: senderId,
            senderName: row.senderName ?? "",
            senderType: row.senderType ?? 1,
            receiverId: row.receiverId ?? "",
            receiverType: row.receiverType ?? 1,
            contentType: contentType,
            sequence: Int64(row.sequence ?? "") ?? 0,
            userSeq: Int64(row.userSeq ?? "") ?? 0,
            sendTime: row.sendTime ?? 0,
            status: MsgStatus.SENT,
            direction: isMine ? 1 : 0)
        e = fillContent(e, row: row)
        let st: Int = {
            if row.withdrawFlag { return MsgStatus.WITHDRAWN }
            if row.deleteFlag { return MsgStatus.DELETED }
            if !isMine && row.readFlag { return MsgStatus.READ }
            return MsgStatus.SENT
        }()
        e.status = st
        return e
    }

    /// 将 content 填入实体（textContent 兼容 Base64 proto 与 JSON 对象两种形态）
    static func fillContent(_ e0: MessageEntity, row: MsgRow) -> MessageEntity {
        var e = e0
        switch e.contentType {
        case Messages.T_TEXT:
            let t = parseText(row.textContent)
            e.text = t.text
            e.atUsers = t.atUsers
        case Messages.T_IMAGE:
            if let c = Messages.decodeContentImage(row.imageContent) {
                e.mediaUrl = c.imageUrl; e.mediaName = c.imageName; e.mediaSize = c.imageSize
                e.thumbUrl = !c.middleThumbUrl.isEmpty ? c.middleThumbUrl
                    : (!c.miniThumbUrl.isEmpty ? c.miniThumbUrl : c.imageUrl)
            }
        case Messages.T_VOICE:
            if let c = Messages.decodeContentVoice(row.voiceContent) {
                e.mediaUrl = c.voiceUrl; e.duration = c.duration; e.mediaSize = c.voiceSize
            }
        case Messages.T_VIDEO:
            if let c = Messages.decodeContentVideo(row.videoContent) {
                e.mediaUrl = c.videoUrl; e.thumbUrl = c.thumbUrl
                e.miniThumbUrl = parseVideoMiniThumb(c.jsonParam)   // 双遮罩：移动端小图在 jsonParam
                e.mediaName = c.videoName; e.mediaSize = c.videoSize
            }
        case Messages.T_FILE:
            if let c = Messages.decodeContentFile(row.fileContent) {
                e.mediaUrl = c.fileUrl; e.mediaName = c.fileName; e.mediaSize = c.fileSize
            }
        case Messages.T_FACE:
            if let c = Messages.decodeContentFace(row.faceContent) {
                e.faceName = c.faceName; e.faceUrl = c.faceUrl; e.text = c.faceName
            }
        case Messages.T_GEO:
            if let c = Messages.decodeContentGeo(row.geoContent) {
                e.locTitle = c.title; e.locDesc = c.desc; e.lat = c.latitude; e.lng = c.longitude
            }
        case Messages.T_CARD:
            if let c = Messages.decodeContentCard(row.cardContent) {
                e.text = c.cardName; e.mediaUrl = c.cardUrl
            }
        case Messages.T_HTML:
            if let c = Messages.decodeContentHtml(row.htmlContent) {
                e.text = c.html
            }
        case Messages.T_VOIP:
            // 音视频通话消息：voipContent（Base64 proto）+ jsonContent 双形态兜底
            if let v = Messages.decodeContentVoip(row.voipContent) {
                e.jsonContent = voipJson(v); e.text = voipSummary(v)
            } else if let jc = row.jsonContent, !jc.isEmpty {
                e.jsonContent = jc; e.text = voipSummaryFromJson(jc)
            }
        case Messages.T_SYSTEM:
            if let jc = row.jsonContent, !jc.isEmpty {
                e.jsonContent = jc; e.text = systemSummary(jc)
            }
        default: break
        }
        if let citeId = row.citeMessageId, !citeId.isEmpty {
            e.citeMessageId = citeId
            e.citeContent = row.citeContent ?? ""
        }
        if let jc = row.jsonContent, !jc.isEmpty {
            e.jsonContent = jc
        }
        return e
    }

    /// WS 帧版：content 已是解码后的 wire 对象（与 fillContent 等价，形态不同）
    static func fillContentFromWire(_ e0: MessageEntity, chats: Messages.PChatsMsg) -> MessageEntity {
        var e = e0
        switch e.contentType {
        case Messages.T_TEXT:
            if let t = chats.textContent { e.text = t.text; e.atUsers = toJson(t.atUsers) }
        case Messages.T_IMAGE:
            if let c = chats.imageContent {
                e.mediaUrl = c.imageUrl; e.mediaName = c.imageName; e.mediaSize = c.imageSize
                e.thumbUrl = !c.middleThumbUrl.isEmpty ? c.middleThumbUrl
                    : (!c.miniThumbUrl.isEmpty ? c.miniThumbUrl : c.imageUrl)
            }
        case Messages.T_VOICE:
            if let c = chats.voiceContent { e.mediaUrl = c.voiceUrl; e.duration = c.duration; e.mediaSize = c.voiceSize }
        case Messages.T_VIDEO:
            if let c = chats.videoContent {
                e.mediaUrl = c.videoUrl; e.thumbUrl = c.thumbUrl
                e.miniThumbUrl = parseVideoMiniThumb(c.jsonParam)
                e.mediaName = c.videoName; e.mediaSize = c.videoSize
            }
        case Messages.T_FILE:
            if let c = chats.fileContent { e.mediaUrl = c.fileUrl; e.mediaName = c.fileName; e.mediaSize = c.fileSize }
        case Messages.T_FACE:
            if let c = chats.faceContent { e.faceName = c.faceName; e.faceUrl = c.faceUrl; e.text = c.faceName }
        case Messages.T_GEO:
            if let c = chats.geoContent { e.locTitle = c.title; e.locDesc = c.desc; e.lat = c.latitude; e.lng = c.longitude }
        case Messages.T_CARD:
            if let c = chats.cardContent { e.text = c.cardName; e.mediaUrl = c.cardUrl }
        case Messages.T_HTML:
            if let c = chats.htmlContent { e.text = c.html }
        case Messages.T_VOIP:
            if let v = chats.voipContent { e.jsonContent = voipJson(v); e.text = voipSummary(v) }
        default: break
        }
        if !chats.citeMessageId.isEmpty {
            e.citeMessageId = chats.citeMessageId
            e.citeContent = chats.citeMessageContent
        }
        if !chats.jsonContent.isEmpty { e.jsonContent = chats.jsonContent }
        return e
    }

    // MARK: - textContent 解析

    /// textContent 双形态：Base64 proto 字符串 或 {"text":..,"msgAtUsers":[..]} 对象
    static func parseText(_ v: Any?) -> (text: String, atUsers: String) {
        guard let v, !(v is NSNull) else { return ("", "") }
        if let s = v as? String {
            if let t = Messages.decodeContentText(s) { return (t.text, toJson(t.atUsers)) }
            return (s, "")   // 纯文本兜底
        }
        if let d = v as? [String: Any] {
            let j = JsonRow(d)
            let text = j.str("text") ?? ""
            let at = (j.raw("msgAtUsers", "atUsers") as? [Any])?.compactMap { el -> String? in
                if let s = el as? String { return s }
                if let n = el as? NSNumber { return n.stringValue }
                return nil
            } ?? []
            return (text, toJson(at))
        }
        return ("", "")
    }

    /// 视频双遮罩：jsonParam = {"miniThumbUrl":"<移动端小图>"}
    static func parseVideoMiniThumb(_ jsonParam: String) -> String {
        guard let d = jsonParam.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = o["miniThumbUrl"] as? String else { return "" }
        return s
    }

    // MARK: - 摘要

    /// 会话摘要口径（对齐 PC/安卓 MsgCodec.summary）：超 50 字取前 47 + "..."
    static func summary(_ e: MessageEntity) -> String {
        let s: String
        switch e.contentType {
        case Messages.T_TEXT: s = e.text
        case Messages.T_IMAGE: s = "[图片]"
        case Messages.T_VOICE: s = "[语音]"
        case Messages.T_VIDEO: s = "[视频]"
        case Messages.T_FILE: s = "[文件]"
        case Messages.T_FACE: s = "[表情]"
        case Messages.T_GEO: s = "[位置]"
        case Messages.T_MERGE: s = "[聊天记录]"
        case Messages.T_SYSTEM: s = "[群通知]"
        case Messages.T_VOIP: s = "[语音通话]"
        default: s = e.text.isEmpty ? "[消息]" : e.text
        }
        let one = oneLine(s)
        return one.count > 50 ? String(one.prefix(47)) + "..." : one
    }

    /// 单行化：与 Qt QString::simplified() 同口径（换行/制表/连续空格 → 单空格，去首尾）
    static func oneLine(_ s: String) -> String {
        let parts = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return parts.joined(separator: " ")
    }

    // MARK: - VOIP / 系统消息摘要（M3 深化，先与安卓文案对齐）

    static func voipSummary(_ v: Messages.WVoip) -> String {
        switch v.callStatus {
        case "1": return "已取消"
        case "2": return "对方忙线中"
        case "3": return "已拒绝"
        case "4": return "对方已取消"
        case "5": return "通话时长 " + fmtDuration(v.callDuration)
        case "6": return "对方已拒绝"
        case "7": return "已取消"
        case "8": return "对方已拒绝"
        default: return "[语音通话]"
        }
    }

    static func voipSummaryFromJson(_ json: String) -> String {
        guard let d = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return "[语音通话]" }
        var v = Messages.WVoip()
        v.callStatus = (o["callStatus"] as? String) ?? ""
        v.callDuration = (o["callDuration"] as? String) ?? ""
        return voipSummary(v)
    }

    static func voipJson(_ v: Messages.WVoip) -> String {
        let o: [String: String] = [
            "callType": v.callType, "callStatus": v.callStatus, "callTime": v.callTime,
            "callDuration": v.callDuration, "callResult": v.callResult,
        ]
        return toJson(o)
    }

    /// jsonContent → WVoip（解析失败给全空对象，jsonContent 仍兜底——对齐安卓 ChatEngine.voipFromJson）
    static func voipFromJson(_ json: String) -> Messages.WVoip {
        guard !json.isEmpty,
              let d = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            return Messages.WVoip()
        }
        var v = Messages.WVoip()
        v.callType = o["callType"] as? String ?? ""
        v.callStatus = o["callStatus"] as? String ?? ""
        v.callTime = o["callTime"] as? String ?? ""
        v.callDuration = o["callDuration"] as? String ?? ""
        v.callResult = o["callResult"] as? String ?? ""
        return v
    }

    /// 系统消息摘要（SysMsgContent JSON → 文案；M2 先覆盖群通知基础态，与安卓对齐后补全）
    static func systemSummary(_ json: String) -> String {
        guard let d = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let type = (o["type"] as? NSNumber)?.intValue else { return "[群通知]" }
        switch type {
        case 1: return ((o["groupName"] as? String).map { "您已加入群聊「\($0)」" }) ?? "您已加入群聊"
        default: return "[群通知]"
        }
    }

    static func fmtDuration(_ sec: String) -> String {
        guard let n = Int64(sec), n > 0 else { return "0秒" }
        if n < 60 { return "\(n)秒" }
        return "\(n / 60)分\(n % 60)秒"
    }

    // MARK: - JSON 助手

    static func toJson(_ arr: [String]) -> String {
        guard !arr.isEmpty, let d = try? JSONSerialization.data(withJSONObject: arr) else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    static func toJson(_ o: [String: String]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
}
