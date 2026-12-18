import XCTest
@testable import NexLink

/// M3 L0：发送链路（黄金发送帧 / REST body / ACK 状态机 / 历史分页）。
/// 黄金帧经 Python 复刻安卓 buildFrame 逐字节验算（2026-12-19）。
final class SendTests: XCTestCase {

    private var store: SQLiteStore { SQLiteStore.shared }

    /// 安卓 buildFrame 同构出站消息（text）。
    /// 黄金帧测试用固定 contextId（帧内容锁值）；落库类测试各自覆盖。
    private func outgoingText(text: String = "你好",
                              senderName: String = "测试甲",
                              atUsers: String = "",
                              contextId: String = "abc123def456") -> MessageEntity {
        var e = MessageEntity()
        e.sid = ""
        e.contextId = contextId
        // conversationId 每次加随机后缀：SQLiteStore.shared 跨测试共享，防同会话串数据
        e.conversationId = MsgCodec.p2pConversationId("13900000001", "13900000002")
            + "-t\(UUID().uuidString.prefix(8))"
        e.chatType = Messages.CHAT_P2P
        e.senderId = "13900000001"
        e.senderName = senderName
        e.receiverId = "13900000002"
        e.receiverType = Messages.U_NORMAL
        e.contentType = Messages.T_TEXT
        e.text = text
        e.atUsers = atUsers
        e.sendTime = 1_700_000_000_000
        e.direction = 1
        e.status = MsgStatus.SENDING
        return e
    }

    // MARK: - 黄金发送帧

    func testGoldenSendFrame() {
        var e = outgoingText()
        e.citeMessageId = ""; e.citeContent = ""; e.topicId = ""
        let frame = ChatEngine.buildFrame(e, messageId: "mid-1")
        XCTAssertEqual(frame.msgType, Messages.MT_CHAT)
        let hex = Messages.encodeProtoMsg(frame).map { String(format: "%02x", $0) }.joined()
        // header{mid-1(注入), sender(1,13900000001,测试甲), receiver(1,...002), ctx, sendTime} + chats{text 你好}
        XCTAssertEqual(hex,
            "12560a056d69642d31121a0801120b31333930303030303030311a09e6b58be8af95e794b2"
          + "1a1c0801120b31333930303030303030321a0b3133393030303030303032220c61626331323364656634353638"
          + "80d095ffbc311a0c0a0a5a080a06e4bda0e5a5bd")
    }

    /// 头部 messageId 独立于 contextId（安卓 buildFrame 里各自生成 UUID，此处固定值锁帧）
    func testSendFrameUsesContextIdForAck() {
        let e = outgoingText()
        let frame = ChatEngine.buildFrame(e)
        XCTAssertEqual(frame.header?.contextId, "abc123def456")
        XCTAssertEqual(frame.chatsMsg?.textContent?.text, "你好")
        XCTAssertEqual(frame.chatsMsg?.chatType, Messages.CHAT_P2P)
    }

    func testSendFrameAtUsers() {
        let e = outgoingText(atUsers: "[\"u1\",\"u2\"]")
        let frame = ChatEngine.buildFrame(e)
        XCTAssertEqual(frame.chatsMsg?.textContent?.atUsers, ["u1", "u2"])
    }

    // MARK: - REST body（对齐安卓 HttpApi.restSend 组装）

    func testRestSendBodyText() throws {
        let e = outgoingText(atUsers: "[\"u9\"]")
        let body = MsgApi.restSendBody(e)
        XCTAssertEqual(body["chatType"] as? Int, Messages.CHAT_P2P)
        XCTAssertEqual(body["contentType"] as? Int, Messages.T_TEXT)
        XCTAssertEqual(body["senderId"] as? String, "13900000001")
        XCTAssertEqual(body["receiverType"] as? Int, Messages.U_NORMAL)
        XCTAssertEqual(body["contextId"] as? String, "abc123def456")
        let tc = try XCTUnwrap(body["textContent"] as? [String: Any])
        XCTAssertEqual(tc["text"] as? String, "你好")
        XCTAssertEqual(tc["msgAtUsers"] as? [String], ["u9"])
    }

    func testRestSendBodyFile() throws {
        var e = outgoingText()
        e.contentType = Messages.T_FILE
        e.text = ""
        e.mediaUrl = "https://oss/f.pdf"
        e.mediaName = "报告.pdf"
        e.mediaSize = "2048"
        let body = MsgApi.restSendBody(e)
        XCTAssertEqual(body["contentType"] as? Int, Messages.T_FILE)
        let b64 = try XCTUnwrap(body["fileContent"] as? String)
        // Base64 proto 解出来必须是 file{url,name,size}（字段 1/2/3）
        let data = try XCTUnwrap(Messages.unB64(b64))
        var r = Pb.Reader(data)
        XCTAssertEqual(r.beginField()?.0, 1)
        XCTAssertEqual(r.readStr(), "https://oss/f.pdf")
        XCTAssertEqual(r.beginField()?.0, 2)
        XCTAssertEqual(r.readStr(), "报告.pdf")
        XCTAssertEqual(r.beginField()?.0, 3)
        XCTAssertEqual(r.readStr(), "2048")
        XCTAssertNil(r.beginField())
    }

    func testRestSendBodyNoEmptyTopic() {
        let e = outgoingText()
        let body = MsgApi.restSendBody(e)
        XCTAssertNil(body["topicId"])
        XCTAssertNil(body["citeMessageId"])
    }

    // MARK: - ACK 状态机（SQLiteStore 层）

    func testAckLifecycle() throws {
        let store = SQLiteStore.shared
        let ctx = "ack-" + UUID().uuidString
        var e = outgoingText(contextId: ctx)
        e.status = MsgStatus.SENDING
        store.insertMessage(e)
        let inserted = try XCTUnwrap(store.messageByContextId(e.conversationId, e.contextId))

        // ACK：回填 sid/seq + 置 SENT
        store.ackByContextId(e.conversationId, e.contextId, "srv-1", 99)
        let acked = try XCTUnwrap(store.messageByMid(inserted.mid))
        XCTAssertEqual(acked.status, MsgStatus.SENT)
        XCTAssertEqual(acked.sid, "srv-1")
        XCTAssertEqual(acked.sequence, 99)

        // pending 列表：ACK 后应查不到
        XCTAssertTrue(store.allPending().isEmpty)
    }

    func testAckWatchdogMarksFailed() {
        let store = SQLiteStore.shared
        var e = outgoingText(contextId: "wd-" + UUID().uuidString)
        e.sendTime = Int64(Date().timeIntervalSince1970 * 1000) - 60_000   // 60s 前发出
        store.insertMessage(e)
        // 模拟 watchdog 判定（sendTime < now-30s → 置失败）
        for p in store.allPending() where p.sendTime < Int64(Date().timeIntervalSince1970 * 1000) - 30_000 {
            store.setStatusByMid(p.mid, MsgStatus.SEND_FAILED)
        }
        let m = store.messagesByConv(e.conversationId).first
        XCTAssertEqual(m?.status, MsgStatus.SEND_FAILED)
    }

    // MARK: - 历史分页

    func testMessagesByConvPaging() {
        let store = SQLiteStore.shared
        var e = outgoingText(contextId: "pg-" + UUID().uuidString)
        for i in 0..<25 {
            e.contextId = "ctx-\(i)"
            e.text = "msg\(i)"
            e.sendTime = 1_700_000_000_000 + Int64(i)
            store.insertMessage(e)
        }
        // 最新一页 20 条（时间正序：msg5..msg24）
        let page1 = store.messagesByConv(e.conversationId, limit: 20)
        XCTAssertEqual(page1.count, 20)
        XCTAssertEqual(page1.first?.text, "msg5")
        XCTAssertEqual(page1.last?.text, "msg24")
        // 上翻一页（beforeMid=page1.first.mid → msg0..msg4）
        let page2 = store.messagesByConv(e.conversationId, limit: 20, beforeMid: page1.first!.mid)
        XCTAssertEqual(page2.count, 5)
        XCTAssertEqual(page2.first?.text, "msg0")
    }
}
