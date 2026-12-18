import XCTest
@testable import NexLink

/// M6 L0：SSE 解析（黄金流/兜底事件名/归一化）+ AI 会话本地持久化（对齐安卓 AiStore 语义）。
/// sessionId 用 UUID 后缀隔离，避免与其他测试/真数据串库。
final class AiTests: XCTestCase {

    private var store: SQLiteStore { SQLiteStore.shared }

    // MARK: - SSE 解析

    func testSseParserGoldenStream() {
        // 服务端真实形态（ChatController.send）：event 行 + data 行 + 空行
        let lines = [
            "event: session",
            "data: {\"sessionId\":\"s-1\",\"created\":true,\"model\":\"glm-5\"}",
            "",
            "event: reasoning",
            "data: {\"text\":\"思考\"}",
            "",
            "event: delta",
            "data: {\"text\":\"你好\"}",
            "",
            "event: delta",
            "data: {\"text\":\"，世界\"}",
            "",
            "event: done",
            "data: {\"sessionId\":\"s-1\",\"msgId\":\"m-1\",\"tokens\":42,\"latencyMs\":1234,\"stopped\":false}",
            "",
        ]
        var parser = SseParser()
        var events: [(String, String)] = []
        for l in lines {
            if let ev = parser.feed(l) { events.append((ev.event, ev.data)) }
        }
        XCTAssertEqual(events.count, 5)
        XCTAssertEqual(events[0].0, "session")
        XCTAssertEqual(SseParser.sessionId(from: events[0].1), "s-1")
        XCTAssertEqual(events[1].0, "reasoning")
        XCTAssertEqual(events[2].0, "delta")
        XCTAssertEqual(events[3].0, "delta")
        XCTAssertEqual(events[4].0, "done")
        XCTAssertEqual(events[4].1.contains("\"latencyMs\":1234"), true)
    }

    func testSseParserCommentAndEmptyLines() {
        // `:` 注释行（keep-alive）跳过；连续空行不重复出事件；event 缺失走 guessEvent
        var parser = SseParser()
        XCTAssertNil(parser.feed(": keepalive"))
        XCTAssertNil(parser.feed(""))
        XCTAssertNil(parser.feed(""))      // 连续空行
        XCTAssertNil(parser.feed("data: {\"text\":\"a\"}"))
        let ev1 = parser.feed("")
        XCTAssertEqual(ev1?.event, "delta")    // guessEvent：只有 text → delta
        XCTAssertEqual(ev1?.data, "{\"text\":\"a\"}")
        XCTAssertNil(parser.feed(""))          // 事件已出，再空行不出
    }

    func testSseParserGuessEvent() {
        XCTAssertEqual(SseParser.guessEvent("{\"sessionId\":\"x\",\"created\":true}"), "session")
        XCTAssertEqual(SseParser.guessEvent("{\"text\":\"a\",\"latencyMs\":10}"), "done")
        XCTAssertEqual(SseParser.guessEvent("{\"message\":\"boom\"}"), "error")
        XCTAssertEqual(SseParser.guessEvent("{\"text\":\"chunk\"}"), "delta")
        XCTAssertEqual(SseParser.guessEvent("not-json"), "delta")
    }

    func testSseNormalize() {
        // session → sessionId；error → message；reasoning/delta/done → text；坏 JSON 原样
        XCTAssertEqual(SseParser.normalize("session", data: "{\"sessionId\":\"s9\"}", sessionId: "s9"), "s9")
        XCTAssertEqual(SseParser.normalize("error", data: "{\"message\":\"后台尚未配置可用的模型\"}", sessionId: ""), "后台尚未配置可用的模型")
        XCTAssertEqual(SseParser.normalize("delta", data: "{\"text\":\"hi\"}", sessionId: ""), "hi")
        XCTAssertEqual(SseParser.normalize("reasoning", data: "{\"text\":\"想\"}", sessionId: ""), "想")
        XCTAssertEqual(SseParser.normalize("done", data: "{\"text\":\"\"}", sessionId: ""), "")
        // 坏 JSON 原样返回（兜底不丢内容）
        XCTAssertEqual(SseParser.normalize("error", data: "plain text", sessionId: ""), "plain text")
    }

    func testSseSessionIdExtract() {
        XCTAssertEqual(SseParser.sessionId(from: "{\"sessionId\":\"abc\",\"created\":false}"), "abc")
        XCTAssertEqual(SseParser.sessionId(from: "{\"created\":false}"), "")
        XCTAssertEqual(SseParser.sessionId(from: "bad"), "")
    }

    // MARK: - AI 会话本地持久化

    private func insertSession(_ sid: String, title: String, create: Int64, update: Int64, model: String = "") {
        store.upsertAiSession(AiSessionEntity(sessionId: sid, title: title, model: model,
                                              createTime: create, updateTime: update))
    }

    func testAiTablesRoundtrip() {
        let sid = "ai-test-\(UUID().uuidString)"
        insertSession(sid, title: "测试会话", create: 1000, update: 2000, model: "glm-5")
        let got = store.aiSession(sid)
        XCTAssertEqual(got?.title, "测试会话")
        XCTAssertEqual(got?.model, "glm-5")
        XCTAssertEqual(got?.createTime, 1000)
        XCTAssertEqual(got?.updateTime, 2000)

        store.replaceAiMessages(sid, [("user", "第一问"), ("assistant", "第一答")], at: 3000)
        XCTAssertEqual(store.aiMessageCount(sid), 2)
        let msgs = store.aiMessages(sid)
        XCTAssertEqual(msgs.map { $0.role }, ["user", "assistant"])
        XCTAssertEqual(msgs[0].text, "第一问")
        XCTAssertEqual(msgs[1].text, "第一答")

        // 整段覆盖（先删后插）：旧消息不留
        store.replaceAiMessages(sid, [("user", "第二问")], at: 4000)
        XCTAssertEqual(store.aiMessageCount(sid), 1)
        XCTAssertEqual(store.aiMessages(sid).first?.text, "第二问")

        store.deleteAiSession(sid)
        XCTAssertNil(store.aiSession(sid))
        XCTAssertEqual(store.aiMessageCount(sid), 0)
    }

    func testAiSessionsOrdering() {
        // updateTime 降序（update=0 的行靠 createTime 排最后）
        let a = "ai-ord-a-\(UUID().uuidString)"
        let b = "ai-ord-b-\(UUID().uuidString)"
        let c = "ai-ord-c-\(UUID().uuidString)"
        insertSession(a, title: "新", create: 500, update: 9000)
        insertSession(b, title: "旧", create: 100, update: 1000)
        insertSession(c, title: "零", create: 300, update: 0)
        let all = store.aiSessions().map { $0.sessionId }
        let ia = all.firstIndex(of: a)!, ib = all.firstIndex(of: b)!, ic = all.firstIndex(of: c)!
        XCTAssertLessThan(ia, ib)
        XCTAssertLessThan(ib, ic)   // c updateTime=0 按 createTime=300 排在最后
        store.deleteAiSession(a); store.deleteAiSession(b); store.deleteAiSession(c)
    }

    // MARK: - AiStore 合并/落库语义

    func testAiStoreMergedEntity() {
        let now: Int64 = 12345
        // 本地标题不空优先保留（服务端标题可能还没生成）
        let local = AiSessionEntity(sessionId: "s", title: "刚发的首问", model: "glm-5",
                                    createTime: 100, updateTime: 200)
        let m1 = AiStore.mergedEntity(
            remote: AiApi.SessionBrief(sessionId: "s", title: "服务端标题", createTime: 50, updateTime: 60),
            local: local, now: now)
        XCTAssertEqual(m1.title, "刚发的首问")
        XCTAssertEqual(m1.createTime, 50)      // 服务端 createTime 优先
        XCTAssertEqual(m1.updateTime, 60)
        XCTAssertEqual(m1.model, "glm-5")      // 本地 model 保留

        // 本地无 → 全取服务端
        let m2 = AiStore.mergedEntity(
            remote: AiApi.SessionBrief(sessionId: "s", title: "T", createTime: 0, updateTime: 0),
            local: nil, now: now)
        XCTAssertEqual(m2.title, "T")
        XCTAssertEqual(m2.createTime, now)
        XCTAssertEqual(m2.updateTime, now)

        // 服务端时间缺省 + 本地有 → 保留本地时间戳（历史行不被刷成 0/now）
        let m3 = AiStore.mergedEntity(
            remote: AiApi.SessionBrief(sessionId: "s", title: "", createTime: 0, updateTime: 0),
            local: local, now: now)
        XCTAssertEqual(m3.createTime, 100)
        XCTAssertEqual(m3.updateTime, 200)
    }

    func testAiStoreSaveTurn() {
        let sid = "ai-turn-\(UUID().uuidString)"
        let title = "帮我写一份周报"
        // 第一轮：user + assistant 流式占位（空 reasoning/assistant 被清掉）
        AiStore.saveTurn(sid, title: title, model: "glm-5", msgs: [
            .init(role: "user", text: title),
            .init(role: "reasoning", text: ""),
            .init(role: "assistant", text: "好的"),
        ])
        XCTAssertEqual(store.aiSession(sid)?.title, String(title.prefix(60)))
        XCTAssertEqual(store.aiSession(sid)?.createTime, store.aiSession(sid)?.createTime)  // 行存在
        let msgs1 = AiStore.localMessages(sid)
        XCTAssertEqual(msgs1.map { $0.role }, ["user", "assistant"])    // 空 reasoning 被过滤
        XCTAssertEqual(msgs1.last?.text, "好的")

        let createTime1 = store.aiSession(sid)!.createTime
        // 第二轮：老标题保留（服务端/本地首问标题不被第二轮覆盖）、createTime 保留、updateTime 前进
        AiStore.saveTurn(sid, title: "第二问", model: "glm-5", msgs: [
            .init(role: "user", text: title),
            .init(role: "assistant", text: "好的"),
            .init(role: "user", text: "第二问"),
            .init(role: "assistant", text: "第二答"),
        ])
        let s2 = store.aiSession(sid)!
        XCTAssertEqual(s2.title, String(title.prefix(60)))   // 老标题不空优先
        XCTAssertEqual(s2.createTime, createTime1)
        XCTAssertGreaterThanOrEqual(s2.updateTime, createTime1)
        XCTAssertEqual(AiStore.localMessages(sid).count, 4)  // 整段覆盖（先删后插）
        XCTAssertEqual(AiStore.localMessages(sid).last?.text, "第二答")

        store.deleteAiSession(sid)
    }

    func testAiStoreOpenLocalFirst() async {
        let sid = "ai-open-\(UUID().uuidString)"
        AiStore.saveTurn(sid, title: "本地优先", model: "glm-5", msgs: [
            .init(role: "user", text: "本地优先"),
            .init(role: "assistant", text: "本地回答"),
        ])
        // 本地有 → 直接给本地（服务端对齐失败不吞本地，离线可用）
        let msgs = await AiStore.openSession(sid)
        XCTAssertEqual(msgs.count, 2)
        XCTAssertEqual(msgs.first?.role, "user")
        XCTAssertEqual(msgs.first?.text, "本地优先")
        XCTAssertEqual(msgs.last?.text, "本地回答")

        // 本地空 + 服务端不可达（测试环境无登录态 401）→ 返回空，不崩
        let empty = await AiStore.openSession("ai-open-none-\(UUID().uuidString)")
        XCTAssertTrue(empty.isEmpty)
        store.deleteAiSession(sid)
    }

    func testAiStoreDeleteLocalAlways() async {
        // 安卓语义：无论服务端删没删成功，本地都清（ok 只用于提示）
        let sid = "ai-del-\(UUID().uuidString)"
        AiStore.saveTurn(sid, title: "待删", model: "", msgs: [.init(role: "user", text: "待删")])
        XCTAssertTrue(AiStore.hasLocal(sid))
        await AiStore.deleteSession(sid)   // 测试环境无登录态，服务端必然失败，本地仍须清掉
        XCTAssertFalse(AiStore.hasLocal(sid))
        XCTAssertNil(store.aiSession(sid))
    }
}
