import XCTest
@testable import NexLink

/// M2 L0：SQLiteStore 基础行为（幂等查找 / 单调升级 / 排序口径）。
/// 跑在模拟器沙箱容器内，测试数据用独立 sid 前缀避免与真数据混淆。
final class StoreTests: XCTestCase {

    private var store: SQLiteStore { SQLiteStore.shared }

    private func makeMsg(_ sid: String, conv: String, time: Int64,
                         status: Int = MsgStatus.SENT, direction: Int = 0,
                         seq: Int64 = 0, text: String = "x") -> MessageEntity {
        var e = MessageEntity()
        e.sid = sid
        e.conversationId = conv
        e.sendTime = time
        e.status = status
        e.direction = direction
        e.sequence = seq
        e.text = text
        e.contentType = Messages.T_TEXT
        return e
    }

    func testInsertAndLookup() {
        let sid = "test-\(UUID().uuidString)"
        let e = makeMsg(sid, conv: "test-conv", time: 1000, seq: 5)
        store.insertMessage(e)
        let found = store.messageBySid(sid)
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.sid, sid)
        XCTAssertEqual(found?.text, "x")
        XCTAssertEqual(found?.sequence, 5)
        XCTAssertEqual(found?.status, MsgStatus.SENT)
        store.updateMessage({ var m = found!; m.status = MsgStatus.READ; return m }())
        XCTAssertEqual(store.messageBySid(sid)?.status, MsgStatus.READ)
    }

    func testContextIdLookup() {
        let cid = "test-ctx-\(UUID().uuidString)"
        var e = makeMsg("test-\(UUID().uuidString)", conv: "test-conv", time: 1000)
        e.contextId = cid
        store.insertMessage(e)
        XCTAssertNotNil(store.messageByContextId("test-conv", cid))
        XCTAssertNil(store.messageByContextId("test-conv", "nope"))
    }

    func testConversationOrdering() {
        let p = "test-order-\(UUID().uuidString.prefix(6))"
        // pinned 旧时间也要排最前；同 pinned 按 updatedAt 降序
        var pinned = ConversationEntity(sessionId: "\(p)-pinned", updatedAt: 100)
        pinned.isPinned = true
        let newer = ConversationEntity(sessionId: "\(p)-newer", updatedAt: 900)
        let older = ConversationEntity(sessionId: "\(p)-older", updatedAt: 200)
        store.upsertConversation(pinned)
        store.upsertConversation(newer)
        store.upsertConversation(older)
        let all = store.allConversations()
        let ids = all.map { $0.sessionId }
        XCTAssertTrue(ids.firstIndex(of: "\(p)-pinned")! < ids.firstIndex(of: "\(p)-newer")!)
        XCTAssertTrue(ids.firstIndex(of: "\(p)-newer")! < ids.firstIndex(of: "\(p)-older")!)
        // 清理
        for id in [pinned.sessionId, newer.sessionId, older.sessionId] {
            if let c = store.conversationById(id) {
                var del = c; del.updatedAt = -1
                store.upsertConversation(del)
            }
        }
    }

    func testAdvanceMaxSeqMonotonic() {
        let id = "test-seq-\(UUID().uuidString)"
        store.upsertConversation(ConversationEntity(sessionId: id, updatedAt: 1))
        store.advanceMaxSeq(id, 10)
        XCTAssertEqual(store.conversationById(id)?.maxSeq, 10)
        store.advanceMaxSeq(id, 5)     // 小 seq 不回退
        XCTAssertEqual(store.conversationById(id)?.maxSeq, 10)
        store.advanceMaxSeq(id, 20)
        XCTAssertEqual(store.conversationById(id)?.maxSeq, 20)
    }

    func testUserUpsert() {
        let id = "test-user-\(UUID().uuidString)"
        var u = UserEntity(openId: id)
        u.name = "A"
        store.upsertUser(u)
        u = store.userById(id)!
        u.avatar = "http://a/1"
        store.upsertUser(u)
        let found = store.userById(id)
        XCTAssertEqual(found?.name, "A")
        XCTAssertEqual(found?.avatar, "http://a/1")
    }
}
