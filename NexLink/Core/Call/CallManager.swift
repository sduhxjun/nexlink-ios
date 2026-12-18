import Foundation
import Combine

/// 1v1 音频通话状态机（M5，逐行对齐安卓 CallManager.kt，行为即规格）。
///
/// 信令通道：WS notify {N_VOIP}，payload {kind:"rtc_signal", action, callId, channel,
/// callType, from, fromName, ts}，由 im-connect 直推被叫在线设备，不落库。
/// 媒体通道：声网 RTC，进频道凭据 /im-subscriber/rtc/token（uid = openId userAccount）。
///
/// 流程：主叫 invite → 被叫 RINGING（30s 自动拒）→ accept → 双方进频道 → 任一 hangup；
/// 主叫等待应答 60s 自动 cancel；忙线立刻回 busy。
/// 通话记录：无论成败，结束后由**发起端**发 T_VOIP 聊天消息入历史（被叫不发，防双份）。
@MainActor
final class CallManager: ObservableObject {

    enum Phase: Equatable { case idle, callingOut, ringing, inCall }

    struct CallUi: Equatable {
        var phase: Phase = .idle
        var peerId = ""
        var peerName = ""
        var callType = "audio"
        var isCaller = false
        var muted = false
        var selfJoined = false
        var peerJoined = false
        var durationSec: Int64 = 0
        var hint = ""
    }

    @Published var ui = CallUi()

    static let shared = CallManager(box: AgoraCallBox())

    // 纯函数常量（与安卓一致）
    static let ringTimeoutCalleeMs: Int64 = 30_000
    static let callTimeoutCallerMs: Int64 = 60_000
    static let staleSignalMs: Int64 = 60_000

    private let box: CallEngineBox
    private var callId = ""
    private var channel = ""
    private var peerId = ""
    private var peerName = ""
    private var callType = "audio"
    private var isCaller = false
    private var startAt: Int64 = 0
    private var connectedAt: Int64 = 0
    private var tokenReady = false
    private var joinPending = false
    private var appId = ""
    private var token = ""

    private var timerTask: Task<Void, Never>?
    private var durationTask: Task<Void, Never>?

    init(box: CallEngineBox) {
        self.box = box
        bindBox()
    }

    private func bindBox() {
        // Agora 回调在引擎自有线程，必须跳回 MainActor 再碰 @Published（军规矩：UI 状态只主线程改）
        box.onSelfJoined = { [weak self] in
            Task { @MainActor in
                guard let self, self.ui.phase == .inCall else { return }
                self.ui.selfJoined = true
                self.ui.hint = self.ui.peerJoined ? "通话中" : "等待对方接入…"
            }
        }
        box.onPeerJoined = { [weak self] in
            Task { @MainActor in
                guard let self, self.connectedAt == 0 else { return }
                self.connectedAt = Self.nowMs()
                self.ui.peerJoined = true
                self.ui.hint = "通话中"
                self.startDurationTick()
            }
        }
        box.onPeerLost = { [weak self] in
            Task { @MainActor in
                guard let self, self.ui.phase == .inCall else { return }
                // 对端掉线兜底（对端通常已发 hangup）
                self.endCall("remoteLost")
            }
        }
        box.onError = { _ in }   // 仅日志级别；结束走信令/超时路径
    }

    // ==================== 对外入口 ====================

    func startCall(peer: String, name: String, type: String = "audio") {
        guard ui.phase == .idle, !peer.isEmpty else { return }
        callId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).description
        channel = "call_\(callId)"
        peerId = peer
        peerName = name.isEmpty ? peer : name
        callType = type == "video" ? "video" : "audio"
        isCaller = true
        startAt = Self.nowMs()
        connectedAt = 0
        tokenReady = false
        joinPending = false
        ui = CallUi(phase: .callingOut, peerId: peerId, peerName: peerName,
                    callType: callType, isCaller: true, hint: "正在呼叫…")
        fetchToken()
        let selfName = HttpClient.shared.credentialProvider()?.userName ?? ""
        ChatEngine.shared.sendRtcSignal(
            peerId: peerId,
            payload: Self.makeSignal("invite", callId: callId, channel: channel,
                                     callType: callType, from: ChatEngine.shared.ownerId,
                                     fromName: selfName, ts: Self.nowMs()))
        startTimer(ms: Self.callTimeoutCallerMs) { [weak self] in
            if self?.ui.phase == .callingOut { self?.endCall("timeout") }
        }
    }

    /// 被叫接听
    func accept() {
        guard ui.phase == .ringing else { return }
        connectedAt = 0
        tokenReady = false
        joinPending = true
        ui.phase = .inCall
        ui.hint = "正在连接…"
        fetchToken()
        ChatEngine.shared.sendRtcSignal(
            peerId: peerId,
            payload: Self.makeSignal("accept", callId: callId, channel: channel,
                                     callType: callType, from: ChatEngine.shared.ownerId,
                                     fromName: selfName(), ts: Self.nowMs()))
    }

    /// 被叫拒绝
    func reject() {
        guard ui.phase == .ringing else { return }
        ChatEngine.shared.sendRtcSignal(
            peerId: peerId,
            payload: Self.makeSignal("reject", callId: callId, channel: channel,
                                     callType: callType, from: ChatEngine.shared.ownerId,
                                     fromName: selfName(), ts: Self.nowMs()))
        endCall("rejected")
    }

    /// 任一端挂断 / 主叫取消
    func hangUp() {
        switch ui.phase {
        case .idle:
            return
        case .callingOut:
            ChatEngine.shared.sendRtcSignal(
                peerId: peerId,
                payload: Self.makeSignal("cancel", callId: callId, channel: channel,
                                         callType: callType, from: ChatEngine.shared.ownerId,
                                         fromName: selfName(), ts: Self.nowMs()))
            endCall("canceled")
        default:
            ChatEngine.shared.sendRtcSignal(
                peerId: peerId,
                payload: Self.makeSignal("hangup", callId: callId, channel: channel,
                                         callType: callType, from: ChatEngine.shared.ownerId,
                                         fromName: selfName(), ts: Self.nowMs()))
            endCall("hangup")
        }
    }

    func toggleMute() {
        let next = !ui.muted
        box.setMuted(next)
        ui.muted = next
    }

    /// 退出登录 / 被踢：静默收摊，不发信令
    func forceReset() {
        box.leave()
        timerTask?.cancel()
        durationTask?.cancel()
        resetFields()
        ui = CallUi()
    }

    // ==================== 信令接收（ChatEngine.onNotify 分发） ====================

    struct Signal {
        var action = ""
        var callId = ""
        var from = ""
        var fromName = ""
        var channel = ""
        var callType = ""
        var ts: Int64 = 0

        nonisolated static func parse(_ json: String) -> Signal {
            guard let d = json.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                return Signal()
            }
            func s(_ k: String) -> String {
                (o[k] as? String) ?? ((o[k] as? NSNumber)?.stringValue ?? "")
            }
            var r = Signal()
            r.action = s("action")
            r.callId = s("callId")
            r.from = s("from")
            r.fromName = s("fromName")
            r.channel = s("channel")
            r.callType = s("callType")
            if let n = o["ts"] as? NSNumber { r.ts = n.int64Value }
            else if let str = o["ts"] as? String { r.ts = Int64(str) ?? 0 }
            return r
        }
    }

    func onSignal(action: String, callId: String, from: String, fromName: String,
                  channel: String, callType: String, ts: Int64) {
        // 陈旧信令防护：断线重连补推的历史信令不该再响铃
        if Self.isStale(ts, now: Self.nowMs()) { return }
        switch action {
        case "invite":
            onInvite(cid: callId, from: from, fromName: fromName, ch: channel, type: callType)
        case "accept":
            if !self.callId.isEmpty && !callId.isEmpty && callId != self.callId { return }
            guard ui.phase == .callingOut else { return }
            connectedAt = 0
            ui.phase = .inCall
            ui.hint = "对方已接听，正在连接…"
            timerTask?.cancel()
            joinPending = true
            if tokenReady { joinChannel() }
        case "reject":
            if ui.phase == .callingOut { endCall("rejected") }
        case "busy":
            if ui.phase == .callingOut { endCall("busy") }
        case "cancel":
            if ui.phase == .ringing { endCall("canceled") }
        case "hangup":
            if ui.phase == .inCall || ui.phase == .ringing { endCall("hangup") }
        default:
            break
        }
    }

    private func onInvite(cid: String, from: String, fromName: String, ch: String, type: String) {
        guard ui.phase == .idle, !from.isEmpty else {
            // 忙线：让对方立刻收摊，别干等 60s
            guard !from.isEmpty else { return }
            ChatEngine.shared.sendRtcSignal(
                peerId: from,
                payload: Self.makeSignal("busy", callId: cid, channel: ch,
                                         callType: type, from: ChatEngine.shared.ownerId,
                                         fromName: selfName(), ts: Self.nowMs()))
            return
        }
        callId = cid
        channel = ch.isEmpty ? "call_\(cid)" : ch
        peerId = from
        peerName = fromName.isEmpty ? from : fromName
        callType = type == "video" ? "video" : "audio"
        isCaller = false
        startAt = Self.nowMs()
        connectedAt = 0
        tokenReady = false
        joinPending = false
        ui = CallUi(phase: .ringing, peerId: peerId, peerName: peerName,
                    callType: callType, isCaller: false,
                    hint: callType == "video" ? "邀请你视频通话" : "邀请你语音通话")
        startTimer(ms: Self.ringTimeoutCalleeMs) { [weak self] in
            if self?.ui.phase == .ringing { self?.reject() }
        }
    }

    // ==================== 声网 ====================

    private func fetchToken() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let cred = try await MsgApi.rtcToken(self.channel)
                guard self.ui.phase != .idle else { return }
                self.appId = cred.appId
                self.token = cred.token
                self.tokenReady = true
                if self.joinPending { self.joinChannel() }
            } catch {
                if self.ui.phase != .idle { self.endCall("error") }
            }
        }
    }

    private func joinChannel() {
        joinPending = false
        guard tokenReady else {
            joinPending = true
            return
        }
        guard !appId.isEmpty else {
            endCall("error")
            return
        }
        box.setup(appId: appId)
        box.join(channel: channel, account: ChatEngine.shared.ownerId, token: token)
    }

    // ==================== 计时 ====================

    private func startTimer(ms: Int64, onTimeout: @escaping () -> Void) {
        timerTask?.cancel()
        guard ms > 0 else { return }
        timerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            guard self != nil, !Task.isCancelled else { return }
            onTimeout()
        }
    }

    private func startDurationTick() {
        durationTask?.cancel()
        durationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                if self.ui.phase != .inCall { return }
                if self.connectedAt > 0 {
                    self.ui.durationSec = (Self.nowMs() - self.connectedAt) / 1000
                }
            }
        }
    }

    // ==================== 结束 ====================

    private func endCall(_ reason: String) {
        box.leave()
        timerTask?.cancel()
        durationTask?.cancel()
        // 通话记录（军拍板 2026-11-11）：无论成败，发起端发 VOIP 聊天消息入历史；被叫不发
        let hadCall = !callId.isEmpty && !peerId.isEmpty
        let wasCaller = isCaller
        let peer = peerId
        let peerNm = peerName
        let ctype = callType
        let st = startAt
        let ct = connectedAt
        resetFields()
        ui = CallUi()
        if hadCall && wasCaller {
            let selfName = HttpClient.shared.credentialProvider()?.userName ?? ""
            Task {
                await ChatEngine.shared.sendVoipRecord(
                    peerId: peer, peerName: peerNm, callType: ctype,
                    startTime: st, connectedTime: ct, reason: reason,
                    selfName: selfName)
            }
        }
        // 结束后释放引擎：长期持有占麦克风焦点（对齐安卓 300ms 延迟 + idle 检查）
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if self?.ui.phase == .idle { self?.box.destroy() }
        }
    }

    private func resetFields() {
        callId = ""
        channel = ""
        peerId = ""
        peerName = ""
        callType = "audio"
        isCaller = false
        startAt = 0
        connectedAt = 0
        tokenReady = false
        joinPending = false
        appId = ""
        token = ""
    }

    private func selfName() -> String {
        HttpClient.shared.credentialProvider()?.userName ?? ""
    }

    // MARK: - 纯函数（CallTests 直测）

    nonisolated static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// 陈旧信令：ts>0 且距 now 超 60s（断线重连补推的历史信令不响铃）
    nonisolated static func isStale(_ ts: Int64, now: Int64) -> Bool {
        ts > 0 && now - ts > staleSignalMs
    }

    /// 通话结果映射（对齐安卓 ChatEngine.sendVoipRecord 的 result 分派）
    nonisolated static func voipResult(reason: String, connectedAt: Int64) -> String {
        if connectedAt > 0 && (reason == "hangup" || reason == "remoteLost") { return "completed" }
        switch reason {
        case "hangup": return "canceled"       // 主叫在接通前挂断
        case "timeout": return "missed"        // 无人接听
        case "rejected": return "rejected"
        case "canceled": return "canceled"
        case "busy": return "busy"
        default: return "error"
        }
    }

    /// 上行信令 JSON（ts 必须是 JSON number：安卓 J_().l 直取 asLong）
    nonisolated static func makeSignal(_ action: String, callId: String, channel: String,
                           callType: String, from: String, fromName: String,
                           ts: Int64) -> String {
        let o: [String: Any] = [
            "kind": "rtc_signal", "action": action, "callId": callId, "channel": channel,
            "callType": callType, "from": from, "fromName": fromName, "ts": Int(ts),
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return "{}" }
        return String(data: d, encoding: .utf8) ?? "{}"
    }
}
