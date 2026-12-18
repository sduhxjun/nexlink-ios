import XCTest
@testable import NexLink

/// M5 通话逻辑测试：纯函数 + 状态机（NoopCallBox 替身，不打网络、不碰声网）。
final class CallTests: XCTestCase {

    // MARK: - 通话结果映射（对齐安卓 ChatEngine.sendVoipRecord result 分派）

    func testVoipResultMapping() {
        // 接通后正常挂断 / 对端掉线 → completed
        XCTAssertEqual(CallManager.voipResult(reason: "hangup", connectedAt: 1000), "completed")
        XCTAssertEqual(CallManager.voipResult(reason: "remoteLost", connectedAt: 1000), "completed")
        // 未接通各态
        XCTAssertEqual(CallManager.voipResult(reason: "hangup", connectedAt: 0), "canceled")
        XCTAssertEqual(CallManager.voipResult(reason: "timeout", connectedAt: 0), "missed")
        XCTAssertEqual(CallManager.voipResult(reason: "rejected", connectedAt: 0), "rejected")
        XCTAssertEqual(CallManager.voipResult(reason: "canceled", connectedAt: 0), "canceled")
        XCTAssertEqual(CallManager.voipResult(reason: "busy", connectedAt: 0), "busy")
        XCTAssertEqual(CallManager.voipResult(reason: "error", connectedAt: 0), "error")
        XCTAssertEqual(CallManager.voipResult(reason: "whatever", connectedAt: 0), "error")
    }

    // MARK: - 陈旧信令防护（断线重连补推的历史信令不响铃）

    func testStaleSignalDrop() {
        let now: Int64 = 1_700_000_000_000
        XCTAssertFalse(CallManager.isStale(0, now: now))                          // ts=0 不判陈旧
        XCTAssertFalse(CallManager.isStale(now - 59_000, now: now))               // 59s 内有效
        XCTAssertFalse(CallManager.isStale(now - 60_000, now: now))               // 恰 60s 边界内
        XCTAssertTrue(CallManager.isStale(now - 60_001, now: now))                // 超 60s 陈旧
    }

    // MARK: - 信令 JSON 组帧/解析（ts 必须是 JSON number：安卓 J_().l 直取 asLong）

    func testSignalRoundtrip() {
        let json = CallManager.makeSignal("invite", callId: "ab12cd34",
                                          channel: "call_ab12cd34", callType: "audio",
                                          from: "13900000001", fromName: "测试甲",
                                          ts: 1_700_000_000_123)
        let sig = CallManager.Signal.parse(json)
        XCTAssertEqual(sig.action, "invite")
        XCTAssertEqual(sig.callId, "ab12cd34")
        XCTAssertEqual(sig.channel, "call_ab12cd34")
        XCTAssertEqual(sig.callType, "audio")
        XCTAssertEqual(sig.from, "13900000001")
        XCTAssertEqual(sig.fromName, "测试甲")
        XCTAssertEqual(sig.ts, 1_700_000_000_123)
        // kind 字段固定（服务端/PC 靠 kind 识别 rtc_signal）
        XCTAssertTrue(json.contains(#""kind":"rtc_signal""#))
    }

    func testSignalParseMalformed() {
        let sig = CallManager.Signal.parse("not json at all")
        XCTAssertEqual(sig.action, "")
        XCTAssertEqual(sig.ts, 0)
    }

    // MARK: - 状态机：被叫来电流程（NoopCallBox，无网络路径）

    @MainActor
    func testCalleeInviteThenCallerCancel() {
        let cm = CallManager(box: NoopCallBox())
        XCTAssertEqual(cm.ui.phase, .idle)

        cm.onSignal(action: "invite", callId: "cid01", from: "13900000001",
                    fromName: "测试甲", channel: "call_cid01", callType: "audio",
                    ts: CallManager.nowMs())
        XCTAssertEqual(cm.ui.phase, .ringing)
        XCTAssertEqual(cm.ui.peerId, "13900000001")
        XCTAssertEqual(cm.ui.peerName, "测试甲")
        XCTAssertEqual(cm.ui.callType, "audio")
        XCTAssertFalse(cm.ui.isCaller)
        XCTAssertEqual(cm.ui.hint, "邀请你语音通话")

        // 主叫取消 → 被叫静默收摊（endCall(canceled)：被叫不发 VOIP 记录）
        cm.onSignal(action: "cancel", callId: "cid01", from: "13900000001",
                    fromName: "测试甲", channel: "call_cid01", callType: "audio",
                    ts: CallManager.nowMs())
        XCTAssertEqual(cm.ui.phase, .idle)
    }

    @MainActor
    func testCalleeStaleInviteDropped() {
        let cm = CallManager(box: NoopCallBox())
        cm.onSignal(action: "invite", callId: "cid02", from: "13900000001",
                    fromName: "测试甲", channel: "call_cid02", callType: "audio",
                    ts: CallManager.nowMs() - 120_000)   // 2 分钟前的补推
        XCTAssertEqual(cm.ui.phase, .idle)               // 不响铃
    }

    @MainActor
    func testCalleeVideoInviteHint() {
        let cm = CallManager(box: NoopCallBox())
        cm.onSignal(action: "invite", callId: "cid03", from: "13900000001",
                    fromName: "测试甲", channel: "call_cid03", callType: "video",
                    ts: CallManager.nowMs())
        XCTAssertEqual(cm.ui.phase, .ringing)
        XCTAssertEqual(cm.ui.hint, "邀请你视频通话")
        XCTAssertEqual(cm.ui.callType, "video")
        cm.hangUp()   // 被叫挂断=拒绝路径（ringing → reject 信令 + 收摊）
        XCTAssertEqual(cm.ui.phase, .idle)
    }

    // MARK: - VOIP 记录帧（T_VOIP：voipContent + jsonContent 双承载，对齐安卓出站）

    func testVoipRecordFrame() throws {
        var e = MessageEntity()
        e.contextId = "ctx-voip-1"
        e.conversationId = "p2p:-408187048:-1530827544"
        e.chatType = Messages.CHAT_P2P
        e.senderId = "13900000001"
        e.senderName = "测试甲"
        e.receiverId = "13900000002"
        e.receiverType = Messages.U_NORMAL
        e.sendTime = 1_700_000_000_000
        e.contentType = Messages.T_VOIP
        e.direction = 1
        var v = Messages.WVoip()
        v.callType = "audio"
        v.callStatus = "ended"
        v.callTime = "1700000000000"
        v.callDuration = "83"
        v.callResult = "completed"
        e.jsonContent = MsgCodec.voipJson(v)

        let frame = ChatEngine.buildFrame(e, messageId: "voip-1")
        XCTAssertEqual(frame.msgType, Messages.MT_CHAT)
        let chats = try XCTUnwrap(frame.chatsMsg)
        XCTAssertEqual(chats.contentType, Messages.T_VOIP)
        let decoded = try XCTUnwrap(chats.voipContent)
        XCTAssertEqual(decoded.callType, "audio")
        XCTAssertEqual(decoded.callStatus, "ended")
        XCTAssertEqual(decoded.callTime, "1700000000000")
        XCTAssertEqual(decoded.callDuration, "83")
        XCTAssertEqual(decoded.callResult, "completed")
        XCTAssertEqual(chats.jsonContent, e.jsonContent)
        // header 语义
        let h = try XCTUnwrap(frame.header)
        XCTAssertEqual(h.messageId, "voip-1")
        XCTAssertEqual(h.sender?.senderId, "13900000001")
        XCTAssertEqual(h.receiver?.receiverId, "13900000002")
    }

    func testVoipJsonRoundtrip() {
        var v = Messages.WVoip()
        v.callType = "video"
        v.callStatus = "ended"
        v.callTime = "123"
        v.callDuration = "45"
        v.callResult = "missed"
        let json = MsgCodec.voipJson(v)
        let back = MsgCodec.voipFromJson(json)
        XCTAssertEqual(back, v)
    }

    // MARK: - RTC 凭据解析（信封 body：测试模式 token 空 + testMode）

    func testParseRtcCredential() throws {
        let env = #"{"code":"00000","message":"成功","body":{"appId":"my-app-id","token":"","uid":"13900000001","testMode":true}}"#
        let c = try MsgApi.parseRtcCredential(Data(env.utf8))
        XCTAssertEqual(c.appId, "my-app-id")
        XCTAssertEqual(c.token, "")
        XCTAssertEqual(c.uid, "13900000001")
        XCTAssertTrue(c.testMode)
    }

    func testParseRtcCredentialRealToken() throws {
        let env = #"{"code":"00000","message":"成功","body":{"appId":"my-app-id","token":"007xxx","uid":"13900000001","testMode":false}}"#
        let c = try MsgApi.parseRtcCredential(Data(env.utf8))
        XCTAssertEqual(c.token, "007xxx")
        XCTAssertFalse(c.testMode)
    }
}
