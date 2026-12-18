import Foundation

/// WS 帧与内容字段的 protobuf 结构（逐行移植安卓 `proto/Messages.kt`，
/// 字段号对齐 pc-client 的 .proto，与服务端 common protobuff 一致）。
enum Messages {

    // ==================== 枚举常量 ====================

    // MessageType
    static let MT_CHAT = 0
    static let MT_EVENT = 1
    static let MT_NOTIFY = 3
    static let MT_SYNC = 4
    static let MT_SYSTEM = 5

    // ChatMsgType
    static let CHAT_P2P = 0
    static let CHAT_P2G = 1
    static let CHAT_FORUM = 2

    // ChatContentType
    static let T_TEXT = 0
    static let T_IMAGE = 1
    static let T_VOICE = 2
    static let T_VIDEO = 3
    static let T_FILE = 4
    static let T_FACE = 5
    static let T_GEO = 6
    static let T_CARD = 7
    static let T_HTML = 8
    static let T_MERGE = 9
    static let T_VOIP = 10
    static let T_SYSTEM = 11
    static let T_JSON = 14

    // AccountTypes
    static let U_NORMAL = 1
    static let U_GROUP = 4
    static let U_FORUM = 7

    // NotifyMsgType
    static let N_CHAT_STATUS = 0
    static let N_EVENT_STATUS = 1
    static let N_SERVER_ACK = 2
    static let N_NEW_MSG = 3
    static let N_ONLINE = 4
    static let N_OFFLINE = 5
    static let N_FORCE_QUIT = 6
    static let N_VOIP = 7

    // ==================== wire 数据结构 ====================

    struct PSender: Equatable { var type: Int = U_NORMAL; var senderId: String = ""; var senderName: String = "" }
    struct PReceiver: Equatable { var type: Int = U_NORMAL; var receiverId: String = ""; var receiverName: String = "" }
    struct PHeader: Equatable {
        var messageId: String = ""
        var sender: PSender? = nil
        var receiver: PReceiver? = nil
        var contextId: String = ""
        var sendTime: Int64 = 0
    }

    struct WText: Equatable { var text: String = ""; var atUsers: [String] = []; var jsonParam: String = "" }
    struct WImage: Equatable {
        var imageUrl: String = ""; var miniThumbUrl: String = ""; var middleThumbUrl: String = ""
        var imageName: String = ""; var imageSize: String = ""
    }
    struct WVoice: Equatable { var voiceUrl: String = ""; var duration: String = ""; var voiceSize: String = "" }
    // 视频双遮罩约定（与 PC 1.2.6 对齐）：thumbUrl = PC 大遮罩；jsonParam = {"miniThumbUrl":"<移动端小遮罩>"}
    struct WVideo: Equatable {
        var videoUrl: String = ""; var thumbUrl: String = ""
        var videoName: String = ""; var videoSize: String = ""
        var jsonParam: String = ""
    }
    struct WVoip: Equatable {
        var callType: String = ""; var callStatus: String = ""; var callTime: String = ""
        var callDuration: String = ""; var callResult: String = ""
    }
    struct WFile: Equatable { var fileUrl: String = ""; var fileName: String = ""; var fileSize: String = "" }
    struct WFace: Equatable { var faceName: String = ""; var faceUrl: String = "" }
    struct WGeo: Equatable { var title: String = ""; var desc: String = ""; var latitude: String = ""; var longitude: String = "" }
    struct WCard: Equatable { var cardName: String = ""; var cardUrl: String = "" }
    struct WHtml: Equatable { var html: String = "" }
    struct WMerge: Equatable { var messageIds: [String] = []; var name: String = ""; var content: String = "" }

    struct PChatsMsg: Equatable {
        var chatType: Int = CHAT_P2P
        var topicId: String = ""
        var citeMessageId: String = ""
        var citeMessageContent: String = ""
        var contentType: Int = T_TEXT
        var textContent: WText? = nil
        var imageContent: WImage? = nil
        var voiceContent: WVoice? = nil
        var videoContent: WVideo? = nil
        var fileContent: WFile? = nil
        var faceContent: WFace? = nil
        var geoContent: WGeo? = nil
        var cardContent: WCard? = nil
        var htmlContent: WHtml? = nil
        var mergeContent: WMerge? = nil
        var voipContent: WVoip? = nil
        var jsonContent: String = ""
    }

    struct PNotifyMsg: Equatable { var msgType: Int = 0; var jsonParam: String = "" }
    struct PEventMsg: Equatable { var eventType: Int = 0; var expireTime: Int64 = 0; var jsonContent: String = "" }

    struct PProtoMsg: Equatable {
        var msgType: Int = MT_CHAT
        var header: PHeader? = nil
        var chatsMsg: PChatsMsg? = nil
        var notifyMsg: PNotifyMsg? = nil
        var eventMsg: PEventMsg? = nil
    }

    // ==================== 编码 ====================

    static func encodeProtoMsg(_ m: PProtoMsg) -> Data {
        Pb.Writer().with { w in
            w.int32(1, m.msgType)
            if let h = m.header {
                w.msg(2) { hw in
                    hw.str(1, h.messageId)
                    if let s = h.sender {
                        hw.msg(2) { sw in
                            sw.int32(1, s.type); sw.str(2, s.senderId); sw.str(3, s.senderName)
                        }
                    }
                    if let r = h.receiver {
                        hw.msg(3) { rw in
                            rw.int32(1, r.type); rw.str(2, r.receiverId); rw.str(3, r.receiverName)
                        }
                    }
                    hw.str(4, h.contextId)
                    hw.int64(7, h.sendTime)
                }
            }
            if m.chatsMsg != nil || m.eventMsg != nil || m.notifyMsg != nil {
                w.msg(3) { bw in
                    if let c = m.chatsMsg { bw.msg(1) { cw in chats(c, cw) } }
                    if let e = m.eventMsg {
                        bw.msg(2) { ew in
                            ew.int32(1, e.eventType)
                            ew.int64(2, e.expireTime)
                            ew.str(3, e.jsonContent)
                        }
                    }
                    if let n = m.notifyMsg {
                        bw.msg(3) { nw in
                            nw.int32(1, n.msgType)
                            nw.str(2, n.jsonParam)
                        }
                    }
                }
            }
        }.toBytes()
    }

    private static func chats(_ c: PChatsMsg, _ w: Pb.Writer) {
        w.int32(1, c.chatType)
        w.str(6, c.topicId)
        w.str(8, c.citeMessageId)
        w.str(9, c.citeMessageContent)
        w.int32(10, c.contentType)
        if let t = c.textContent {
            w.msg(11) { tw in
                tw.strAlways(1, t.text)
                for u in t.atUsers { tw.str(2, u) }
                tw.str(3, t.jsonParam)
            }
        }
        if let i = c.imageContent {
            w.msg(12) { iw in
                iw.str(1, i.imageUrl); iw.str(2, i.miniThumbUrl); iw.str(3, i.middleThumbUrl)
                iw.str(4, i.imageName); iw.str(5, i.imageSize)
            }
        }
        if let v = c.voiceContent {
            w.msg(13) { vw in vw.str(1, v.voiceUrl); vw.str(2, v.duration); vw.str(3, v.voiceSize) }
        }
        if let v = c.videoContent {
            w.msg(14) { vw in
                vw.str(1, v.videoUrl); vw.str(2, v.thumbUrl); vw.str(3, v.videoName); vw.str(4, v.videoSize)
                if !v.jsonParam.isEmpty { vw.str(5, v.jsonParam) }
            }
        }
        if let f = c.fileContent {
            w.msg(15) { fw in fw.str(1, f.fileUrl); fw.str(2, f.fileName); fw.str(3, f.fileSize) }
        }
        if let f = c.faceContent {
            w.msg(16) { fw in fw.str(1, f.faceName); fw.str(2, f.faceUrl) }
        }
        if let g = c.geoContent {
            w.msg(17) { gw in
                gw.str(1, g.title); gw.str(2, g.desc); gw.str(3, g.latitude); gw.str(4, g.longitude)
            }
        }
        if let cd = c.cardContent {
            w.msg(18) { cw in cw.str(1, cd.cardName); cw.str(2, cd.cardUrl) }
        }
        if let h = c.htmlContent {
            w.msg(20) { hw in hw.str(1, h.html) }
        }
        if let m = c.mergeContent {
            w.msg(21) { mw in
                for id in m.messageIds { mw.str(1, id) }
                mw.str(2, m.name)
                mw.str(3, m.content)
            }
        }
        if let v = c.voipContent {
            w.msg(22) { vw in
                vw.str(1, v.callType); vw.str(2, v.callStatus); vw.str(3, v.callTime)
                vw.str(4, v.callDuration); vw.str(5, v.callResult)
            }
        }
        w.str(23, c.jsonContent)
    }

    // ==================== 解码 ====================

    static func decodeProtoMsg(_ data: Data) -> PProtoMsg {
        var out = PProtoMsg()
        var r = Pb.Reader(data)
        while let f = r.beginField() {
            switch f.0 {
            case 1: out.msgType = r.readVarintInt()
            case 2: out.header = decodeHeader(r.readLen())
            case 3:
                var br = Pb.Reader(r.readLen())
                while let bf = br.beginField() {
                    switch bf.0 {
                    case 1: out.chatsMsg = decodeChats(br.readLen())
                    case 2: out.eventMsg = decodeEvent(br.readLen())
                    case 3: out.notifyMsg = decodeNotify(br.readLen())
                    default: br.skip(bf.1)
                    }
                }
            default: r.skip(f.1)
            }
        }
        return out
    }

    static func decodeHeader(_ data: Data) -> PHeader {
        var h = PHeader()
        var r = Pb.Reader(data)
        while let f = r.beginField() {
            switch f.0 {
            case 1: h.messageId = r.readStr()
            case 2:
                var sr = Pb.Reader(r.readLen())
                var s = PSender()
                while let sf = sr.beginField() {
                    switch sf.0 {
                    case 1: s.type = sr.readVarintInt()
                    case 2: s.senderId = sr.readStr()
                    case 3: s.senderName = sr.readStr()
                    default: sr.skip(sf.1)
                    }
                }
                h.sender = s
            case 3:
                var rr = Pb.Reader(r.readLen())
                var rc = PReceiver()
                while let rf = rr.beginField() {
                    switch rf.0 {
                    case 1: rc.type = rr.readVarintInt()
                    case 2: rc.receiverId = rr.readStr()
                    case 3: rc.receiverName = rr.readStr()
                    default: rr.skip(rf.1)
                    }
                }
                h.receiver = rc
            case 4: h.contextId = r.readStr()
            case 7: h.sendTime = r.readVarint()
            default: r.skip(f.1)
            }
        }
        return h
    }

    static func decodeNotify(_ data: Data) -> PNotifyMsg {
        var n = PNotifyMsg()
        var r = Pb.Reader(data)
        while let f = r.beginField() {
            switch f.0 {
            case 1: n.msgType = r.readVarintInt()
            case 2: n.jsonParam = r.readStr()
            default: r.skip(f.1)
            }
        }
        return n
    }

    static func decodeEvent(_ data: Data) -> PEventMsg {
        var e = PEventMsg()
        var r = Pb.Reader(data)
        while let f = r.beginField() {
            switch f.0 {
            case 1: e.eventType = r.readVarintInt()
            case 2: e.expireTime = r.readVarint()
            case 3: e.jsonContent = r.readStr()
            default: r.skip(f.1)
            }
        }
        return e
    }

    static func decodeChats(_ data: Data) -> PChatsMsg {
        var c = PChatsMsg()
        var r = Pb.Reader(data)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.chatType = r.readVarintInt()
            case 6: c.topicId = r.readStr()
            case 8: c.citeMessageId = r.readStr()
            case 9: c.citeMessageContent = r.readStr()
            case 10: c.contentType = r.readVarintInt()
            case 11: c.textContent = decodeText(r.readLen())
            case 12: c.imageContent = decodeImage(r.readLen())
            case 13: c.voiceContent = decodeVoice(r.readLen())
            case 14: c.videoContent = decodeVideo(r.readLen())
            case 15: c.fileContent = decodeFile(r.readLen())
            case 16: c.faceContent = decodeFace(r.readLen())
            case 17: c.geoContent = decodeGeo(r.readLen())
            case 18: c.cardContent = decodeCard(r.readLen())
            case 20: c.htmlContent = decodeHtml(r.readLen())
            case 21: c.mergeContent = decodeMerge(r.readLen())
            case 22: c.voipContent = decodeVoip(r.readLen())
            case 23: c.jsonContent = r.readStr()
            default: r.skip(f.1)
            }
        }
        return c
    }

    private static func strField(_ r: inout Pb.Reader, _ wire: Int) -> String { wire == 2 ? r.readStr() : "" }

    static func decodeText(_ d: Data) -> WText {
        var out = WText(); var at: [String] = []
        var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: out.text = strField(&r, f.1)
            case 2: if f.1 == 2 { at.append(r.readStr()) } else { r.skip(f.1) }
            case 3: out.jsonParam = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        out.atUsers = at
        return out
    }

    static func decodeImage(_ d: Data) -> WImage {
        var c = WImage(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.imageUrl = strField(&r, f.1)
            case 2: c.miniThumbUrl = strField(&r, f.1)
            case 3: c.middleThumbUrl = strField(&r, f.1)
            case 4: c.imageName = strField(&r, f.1)
            case 5: c.imageSize = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeVoice(_ d: Data) -> WVoice {
        var c = WVoice(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.voiceUrl = strField(&r, f.1)
            case 2: c.duration = strField(&r, f.1)
            case 3: c.voiceSize = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeVideo(_ d: Data) -> WVideo {
        var c = WVideo(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.videoUrl = strField(&r, f.1)
            case 2: c.thumbUrl = strField(&r, f.1)
            case 3: c.videoName = strField(&r, f.1)
            case 4: c.videoSize = strField(&r, f.1)
            case 5: c.jsonParam = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeVoip(_ d: Data) -> WVoip {
        var c = WVoip(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.callType = strField(&r, f.1)
            case 2: c.callStatus = strField(&r, f.1)
            case 3: c.callTime = strField(&r, f.1)
            case 4: c.callDuration = strField(&r, f.1)
            case 5: c.callResult = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeFile(_ d: Data) -> WFile {
        var c = WFile(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.fileUrl = strField(&r, f.1)
            case 2: c.fileName = strField(&r, f.1)
            case 3: c.fileSize = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeFace(_ d: Data) -> WFace {
        var c = WFace(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.faceName = strField(&r, f.1)
            case 2: c.faceUrl = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeGeo(_ d: Data) -> WGeo {
        var c = WGeo(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.title = strField(&r, f.1)
            case 2: c.desc = strField(&r, f.1)
            case 3: c.latitude = strField(&r, f.1)
            case 4: c.longitude = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeCard(_ d: Data) -> WCard {
        var c = WCard(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.cardName = strField(&r, f.1)
            case 2: c.cardUrl = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeHtml(_ d: Data) -> WHtml {
        var c = WHtml(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: c.html = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    static func decodeMerge(_ d: Data) -> WMerge {
        var c = WMerge(); var r = Pb.Reader(d)
        while let f = r.beginField() {
            switch f.0 {
            case 1: if f.1 == 2 { c.messageIds.append(r.readStr()) } else { r.skip(f.1) }
            case 2: c.name = strField(&r, f.1)
            case 3: c.content = strField(&r, f.1)
            default: r.skip(f.1)
            }
        }
        return c
    }

    // ==================== 内容字段 base64 编解码（REST 消息行的 content 字段） ====================

    static func b64(_ data: Data) -> String { data.base64EncodedString() }

    static func unB64(_ s: String) -> Data? {
        if let d = Data(base64Encoded: s, options: [.ignoreUnknownCharacters]) { return d }
        // 兼容 URL-safe base64（部分服务端序列化变体）
        let fixed = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: fixed, options: [.ignoreUnknownCharacters])
    }

    /// content 字段（Base64 proto 或空）→ 解码；与安卓 decodeContent 同口径（空/坏数据返回 nil）
    static func decodeContentText(_ s: String?) -> WText? { decodeContent(s, decodeText) }
    static func decodeContentImage(_ s: String?) -> WImage? { decodeContent(s, decodeImage) }
    static func decodeContentVoice(_ s: String?) -> WVoice? { decodeContent(s, decodeVoice) }
    static func decodeContentVideo(_ s: String?) -> WVideo? { decodeContent(s, decodeVideo) }
    static func decodeContentFile(_ s: String?) -> WFile? { decodeContent(s, decodeFile) }
    static func decodeContentFace(_ s: String?) -> WFace? { decodeContent(s, decodeFace) }
    static func decodeContentGeo(_ s: String?) -> WGeo? { decodeContent(s, decodeGeo) }
    static func decodeContentCard(_ s: String?) -> WCard? { decodeContent(s, decodeCard) }
    static func decodeContentVoip(_ s: String?) -> WVoip? { decodeContent(s, decodeVoip) }
    static func decodeContentHtml(_ s: String?) -> WHtml? { decodeContent(s, decodeHtml) }

    private static func decodeContent<T>(_ b64OrJson: String?, _ parser: (Data) -> T) -> T? {
        guard let s = b64OrJson?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
              let raw = unB64(s), !raw.isEmpty else { return nil }
        return parser(raw)
    }
}

extension Pb.Writer {
    /// 便捷构造：Writer().with { ... }.toBytes()
    func with(_ block: (Pb.Writer) -> Void) -> Pb.Writer { block(self); return self }
}
