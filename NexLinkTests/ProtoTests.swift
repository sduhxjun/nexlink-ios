import XCTest
@testable import NexLink

/// M2 L0：protobuf 编解码 + 消息行解析 + 摘要口径。
/// 黄金字节测试锁死 wire format——字段号漂移（服务端契约破坏）会在此立即变红。
final class ProtoTests: XCTestCase {

    // MARK: - varint 编解码

    func testVarintRoundTrip() {
        let cases: [Int64] = [0, 1, 127, 128, 300, 16383, 16384,
                              Int64.max, -1, -300]
        for v in cases {
            let w = Pb.Writer()
            w.int64(1, v)
            var r = Pb.Reader(w.toBytes())
            if v == 0 {
                // proto2 默认值语义：0 不落线（安卓 int32/int64 同口径）
                XCTAssertNil(r.beginField(), "0 should not hit the wire")
            } else {
                XCTAssertEqual(r.beginField()?.0, 1)
                XCTAssertEqual(r.readVarint(), v, "varint round-trip: \(v)")
            }
        }
    }

    // MARK: - PProtoMsg round-trip（全字段）

    func testProtoMsgRoundTrip() {
        var msg = Messages.PProtoMsg(msgType: Messages.MT_CHAT)
        msg.header = Messages.PHeader(
            messageId: "m-1",
            sender: Messages.PSender(type: Messages.U_NORMAL, senderId: "u1", senderName: "张三"),
            receiver: Messages.PReceiver(type: Messages.U_NORMAL, receiverId: "u2", receiverName: "李四"),
            contextId: "ctx-9", sendTime: 1_700_000_000_000)
        var chats = Messages.PChatsMsg(chatType: Messages.CHAT_P2P, topicId: "t1",
                                       contentType: Messages.T_TEXT)
        chats.textContent = Messages.WText(text: "你好，World", atUsers: ["u3"], jsonParam: "{}")
        msg.chatsMsg = chats

        let decoded = Messages.decodeProtoMsg(Messages.encodeProtoMsg(msg))
        XCTAssertEqual(decoded, msg)
    }

    func testProtoMsgNotifyAndEventRoundTrip() {
        var msg = Messages.PProtoMsg(msgType: Messages.MT_NOTIFY)
        msg.notifyMsg = Messages.PNotifyMsg(msgType: Messages.N_NEW_MSG,
                                            jsonParam: "{\"conversationId\":\"c1\"}")
        let d1 = Messages.decodeProtoMsg(Messages.encodeProtoMsg(msg))
        XCTAssertEqual(d1, msg)

        var msg2 = Messages.PProtoMsg(msgType: Messages.MT_EVENT)
        msg2.eventMsg = Messages.PEventMsg(eventType: 2, expireTime: 999, jsonContent: "j")
        let d2 = Messages.decodeProtoMsg(Messages.encodeProtoMsg(msg2))
        XCTAssertEqual(d2, msg2)
    }

    /// 黄金字节：msgType=0(chat) + chats{chatType:0, topicId:"abc", contentType:0, text:"hi"}
    /// 0 值字段不落线（proto2 默认值语义，安卓 int32/int64 同口径）；textContent 走 strAlways 必落。
    /// 黄金值经 Python 复刻安卓 Kotlin 编码逐字节验算（2026-12-18 修正旧错值：误含 08 00、5a 长度错 1）。
    func testGoldenBytes() {
        var msg = Messages.PProtoMsg(msgType: Messages.MT_CHAT)
        var c = Messages.PChatsMsg()
        c.topicId = "abc"
        c.textContent = Messages.WText(text: "hi")
        msg.chatsMsg = c
        let hex = Messages.encodeProtoMsg(msg).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, "1a0d0a0b32036162635a040a026869")
    }

    /// 未知字段跳过（前向兼容：服务端新增字段不炸客户端）
    func testUnknownFieldSkip() {
        var base = Data([0x08, 0x01])                       // field1 varint 1
        base.append(Data([0x4A, 0x03, 0x01, 0x02, 0x03]))   // field9 wire2（未知）len3
        let m = Messages.decodeProtoMsg(base)
        XCTAssertEqual(m.msgType, 1)
    }

    // MARK: - base64 内容

    func testBase64ContentHelpers() {
        let t = Messages.WText(text: "hello")
        let inner = Pb.Writer().with { w in w.strAlways(1, t.text) }.toBytes()
        let s = Messages.b64(inner)
        XCTAssertEqual(Messages.decodeContentText(s)?.text, "hello")
        XCTAssertNil(Messages.decodeContentText(""))
        XCTAssertNil(Messages.decodeContentText("!!!not-base64!!!"))
        // URL-safe base64 兼容
        let urlSafe = s.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        XCTAssertEqual(Messages.decodeContentText(urlSafe)?.text, "hello")
    }

    // MARK: - P2P 会话 id（跨端契约：Java String.hashCode）

    /// 黄金值由 Python 复刻 Java 算法预计算（Int32 溢出环绕 + 31 进制）：
    /// hash("13900000001") = -408187048，hash("13900000002") = -408187047
    func testJavaHashCodeGolden() {
        XCTAssertEqual(MsgCodec.javaHashCode("13900000001"), -408_187_048)
        XCTAssertEqual(MsgCodec.javaHashCode("13900000002"), -408_187_047)
        XCTAssertEqual(MsgCodec.javaHashCode("张三"), 774_889)
        XCTAssertEqual(MsgCodec.javaHashCode(""), 0)
    }

    func testP2pConversationIdGolden() {
        XCTAssertEqual(MsgCodec.p2pConversationId("13900000001", "13900000002"),
                       "p2p:408187048:408187047")
        // 参数顺序无关（哈希降序）
        XCTAssertEqual(MsgCodec.p2pConversationId("13900000002", "13900000001"),
                       "p2p:408187048:408187047")
    }

    // MARK: - 摘要口径

    func testSummaryMapping() {
        func e(_ ct: Int, text: String = "") -> MessageEntity {
            var m = MessageEntity()
            m.contentType = ct
            m.text = text
            return m
        }
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_TEXT, text: "hi")), "hi")
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_IMAGE)), "[图片]")
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_VOICE)), "[语音]")
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_VIDEO)), "[视频]")
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_FILE)), "[文件]")
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_MERGE)), "[聊天记录]")
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_SYSTEM)), "[群通知]")
        XCTAssertEqual(MsgCodec.summary(e(Messages.T_VOIP)), "[语音通话]")
        XCTAssertEqual(MsgCodec.summary(e(99)), "[消息]")
    }

    func testSummaryTruncation() {
        // >50 字取前 47 + "..."（与 PC 完全一致）
        let long = String(repeating: "好", count: 60)
        XCTAssertEqual(MsgCodec.summary({ var m = MessageEntity(); m.contentType = Messages.T_TEXT; m.text = long; return m }()),
                       String(repeating: "好", count: 47) + "...")
        let short = String(repeating: "好", count: 50)
        XCTAssertEqual(MsgCodec.summary({ var m = MessageEntity(); m.contentType = Messages.T_TEXT; m.text = short; return m }()), short)
    }

    func testOneLine() {
        XCTAssertEqual(MsgCodec.oneLine(" a \n b\t c  d "), "a b c d")
    }

    // MARK: - MsgRow → 实体

    private func textRowJSON(textBase64: String) -> Data {
        """
        {"sid":"s1","sequence":"12","userSeq":"34","sendTime":1700000000000,
         "conversationId":"p2p:a:b","chatType":0,"senderId":"a","senderName":"张三",
         "receiverId":"b","contentType":0,"textContent":"\(textBase64)",
         "withdrawFlag":false,"readFlag":false}
        """.data(using: .utf8)!
    }

    func testFromRowTextBase64() throws {
        let inner = Pb.Writer().with { w in
            w.strAlways(1, "你好")
        }.toBytes()
        let j = try XCTUnwrap(JsonRow(textRowJSON(textBase64: Messages.b64(inner))))
        let e = MsgCodec.fromRow(MsgRow(j), ownerId: "b")
        XCTAssertNotNil(e)
        XCTAssertEqual(e?.conversationId, "p2p:a:b")
        XCTAssertEqual(e?.text, "你好")
        XCTAssertEqual(e?.direction, 0)          // 发送者不是自己 → 收
        XCTAssertEqual(e?.sequence, 12)
        XCTAssertEqual(e?.userSeq, 34)
        XCTAssertEqual(e?.status, MsgStatus.SENT)
        // 同一行，自己发送 → 发
        let j2 = try XCTUnwrap(JsonRow(textRowJSON(textBase64: Messages.b64(inner))))
        let e2 = MsgCodec.fromRow(MsgRow(j2), ownerId: "a")
        XCTAssertEqual(e2?.direction, 1)
    }

    func testFromRowTextJsonObject() throws {
        // textContent 对象形态（服务端 JSON 变体）
        let data: Data = """
        {"sid":"s2","sendTime":1700000000000,"conversationId":"p2p:a:b","chatType":0,
         "senderId":"a","contentType":0,
         "textContent":{"text":"对象文本","msgAtUsers":["u1"]},"readFlag":true}
        """.data(using: .utf8)!
        let e = MsgCodec.fromRow(MsgRow(try XCTUnwrap(JsonRow(data))), ownerId: "b")
        XCTAssertEqual(e?.text, "对象文本")
        XCTAssertEqual(e?.atUsers, "[\"u1\"]")
        XCTAssertEqual(e?.status, MsgStatus.READ)   // 他端已读（收方向）
    }

    func testFromRowStatusFlags() throws {
        func row(_ flags: String) throws -> MessageEntity? {
            let data: Data = """
            {"sid":"s3","sendTime":1700000000000,"conversationId":"p2p:a:b","chatType":0,
             "senderId":"a","contentType":0,"textContent":"e30",\(flags)}
            """.data(using: .utf8)!
            return MsgCodec.fromRow(MsgRow(try XCTUnwrap(JsonRow(data))), ownerId: "b")
        }
        XCTAssertEqual(try row("\"withdrawFlag\":true")?.status, MsgStatus.WITHDRAWN)
        XCTAssertEqual(try row("\"deleteFlag\":1")?.status, MsgStatus.DELETED)
        XCTAssertEqual(try row("\"readFlag\":\"1\"")?.status, MsgStatus.READ)
        XCTAssertEqual(try row("\"readFlag\":false")?.status, MsgStatus.SENT)
    }

    func testFromRowSnakeCaseKeys() throws {
        // snake_case 键名形态（服务端双形态并存）
        let data: Data = """
        {"msgId":"s4","send_time":1700000000000,"conversation_id":"p2p:a:b","chat_type":0,
         "sender_id":"a","content_type":4,
         "fileContent":"\(Messages.b64(Pb.Writer().with { w in
             w.str(1, "http://f/1"); w.str(2, "报告.pdf"); w.str(3, "2048")
         }.toBytes()))"}
        """.data(using: .utf8)!
        let e = MsgCodec.fromRow(MsgRow(try XCTUnwrap(JsonRow(data))), ownerId: "b")
        XCTAssertEqual(e?.sid, "s4")
        XCTAssertEqual(e?.sendTime, 1_700_000_000_000)
        XCTAssertEqual(e?.mediaName, "报告.pdf")
        XCTAssertEqual(e?.mediaUrl, "http://f/1")
        XCTAssertEqual(e?.mediaSize, "2048")
    }

    func testMsgPageParse() throws {
        let data: Data = """
        {"msgList":[{"sid":"a","sendTime":1,"conversationId":"c","contentType":0}],
         "hasMore":true,"nextSeq":"99","totalCount":10}
        """.data(using: .utf8)!
        let p = MsgPage(try XCTUnwrap(JsonRow(data)))
        XCTAssertEqual(p.msgList.count, 1)
        XCTAssertTrue(p.hasMore)
        XCTAssertEqual(p.nextSeq, "99")
    }

    func testServerPrefsParse() throws {
        // 契约（PC AuthService::applyPrefsFromJson）：topList[{accountId,type:1|4|7}] + 三列表
        let data: Data = """
        {"code":"00000","body":{"topList":[{"accountId":"u1","type":1},{"accountId":"g1","type":4}],
         "userDisturbList":["u9"],"groupDisturbList":["g9"],"forumDisturbList":["f9"]}}
        """.data(using: .utf8)!
        // 直接测解析语义（MsgApi.serverPrefs 走网络，这里复用同构字段断言）
        let env = try XCTUnwrap(JsonRow(data))
        XCTAssertEqual(env.str("code"), "00000")
        let body = JsonRow(env.raw("body") as! [String: Any])
        let tops = body.raw("topList") as! [[String: Any]]
        XCTAssertEqual(JsonRow(tops[0]).str("accountId"), "u1")
        XCTAssertEqual(JsonRow(tops[0]).int("type"), 1)
        XCTAssertEqual(JsonRow(tops[1]).int("type"), 4)
    }
}
