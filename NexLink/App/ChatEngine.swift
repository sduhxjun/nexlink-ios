import Foundation
import Combine

/// 消息引擎（M2，移植安卓 `repo/ChatEngine.kt` 同步链核心）。
///
/// 全程后台执行（军规矩：主线程只做必须等待的事务——UI 只订阅 @Published conversations）。
/// 同步链（WS 通/登录后 syncAll）：
///   0. 偏好回灌（topList/免打扰，多端一致权威源）
///   1. 社区发现（user-forum-map/list）→ 写扩散 userSync（游标翻页）
///   1.1 消息状态对账 statusSync（已读/撤回/删除，单调升级）
///   2. 群/社区会话 by-seq 读扩散补齐
///   3. 未读校准（SET 收敛，不只增不减）
///   4. peer 资料回源 + 偏好补跑
/// 60s tick：userSync + statusSync + 社区读扩散（不逐群 by-seq，447 群太重——12-13 决议）。
final class ChatEngine: ObservableObject {
    static let shared = ChatEngine()

    @Published private(set) var conversations: [ConversationEntity] = []
    /// 媒体上传/发送失败上浮（聊天页 alert 展示，Android Toast 对应物）
    @Published var mediaError: String? = nil
    /// 当前打开的聊天页会话 id（打开时不计未读，对齐安卓 activeConv）
    var activeConv: String = ""

    let store: SQLiteStore   // internal：聊天页直接读本地库（消息分页，军规矩：全部走 worker 队列）
    private var ws: WsClient?
    private(set) var ownerId: String = ""
    private var syncRunning = false
    private var syncVersion = 0
    private var tickTask: Task<Void, Never>?
    /// WS 断连通知 UI（Session 离线横幅联动）
    let wsConnected = PassthroughSubject<Bool, Never>()

    init(store: SQLiteStore = .shared) {
        self.store = store
    }

    // MARK: - 通话（M5）

    /// 上行通话信令：notify {N_VOIP}，im-connect 查在线注册表直推对端在线设备，不落库。
    /// payload 为已组好的 JSON 字符串（CallManager.makeSignal）。
    func sendRtcSignal(peerId: String, payload: String) {
        guard !peerId.isEmpty, let ws, ws.isConnected else { return }   // 无长连接信令无处可发
        var msg = Messages.PProtoMsg()
        msg.msgType = Messages.MT_NOTIFY
        msg.header = Messages.PHeader(
            messageId: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            sender: Messages.PSender(type: Messages.U_NORMAL, senderId: ownerId,
                                     senderName: HttpClient.shared.credentialProvider()?.userName ?? ""),
            receiver: Messages.PReceiver(type: Messages.U_NORMAL, receiverId: peerId, receiverName: peerId))
        msg.notifyMsg = Messages.PNotifyMsg(msgType: Messages.N_VOIP, jsonParam: payload)
        ws.send(msg)
    }

    /// 通话结束记录（军拍板 2026-11-11，与安卓 sendVoipRecord 同口径）：
    /// 无论成败，**发起端**向被叫发一条 T_VOIP 聊天消息入历史双方可见；被叫不发（防双份）。
    func sendVoipRecord(peerId: String, peerName: String, callType: String,
                        startTime: Int64, connectedTime: Int64, reason: String,
                        selfName: String = "") async {
        guard !peerId.isEmpty else { return }
        let result = CallManager.voipResult(reason: reason, connectedAt: connectedTime)
        let durationSec = connectedTime > 0 ? (now() - connectedTime) / 1000 : 0
        var v = Messages.WVoip()
        v.callType = callType == "video" ? "video" : "audio"
        v.callStatus = "ended"
        v.callTime = String(startTime)
        v.callDuration = String(durationSec)
        v.callResult = result
        let conv = ensureP2pConv(peerId: peerId, peerName: peerName)
        var e = baseOutgoing(conv)
        e.senderName = selfName.isEmpty ? e.senderName : selfName
        e.contentType = Messages.T_VOIP
        e.jsonContent = MsgCodec.voipJson(v)
        sendLocal(e)
    }

    /// 取或建 P2P 会话行（通话记录入历史前必须先有会话，否则消息落库但列表不显示——安卓同款）
    private func ensureP2pConv(peerId: String, peerName: String) -> ConversationEntity {
        let convId = MsgCodec.p2pConversationId(ownerId, peerId)
        if let c = store.conversationById(convId) { return c }
        var c = ConversationEntity(sessionId: convId)
        c.peerId = peerId
        c.peerName = peerName.isEmpty ? peerId : peerName
        c.updatedAt = now()
        store.upsertConversation(c)
        reloadConversations()
        return c
    }

    // MARK: - 游标（对齐安卓 AppConfig.syncSeq / syncStatusTime，按账号隔离）

    private var syncSeq: String {
        get { UserDefaults.standard.string(forKey: "nexlink.syncSeq_\(ownerId)") ?? "0" }
        set { UserDefaults.standard.set(newValue, forKey: "nexlink.syncSeq_\(ownerId)") }
    }

    private var syncStatusTime: Int64 {
        get { Int64(UserDefaults.standard.double(forKey: "nexlink.syncStatusTime_\(ownerId)")) }
        set { UserDefaults.standard.set(Double(newValue), forKey: "nexlink.syncStatusTime_\(ownerId)") }
    }

    // MARK: - 生命周期

    func start(ownerId: String) {
        guard self.ownerId != ownerId || ws == nil else { return }
        self.ownerId = ownerId
        reloadConversations()
        startWs()
        ensureTickLoop()
        // 启动恢复在途消息（对齐安卓 resendPendingOnBoot：超时置失败，未超时重发）
        resendPendingOnBoot()
        // WS 未通时也先拉一轮（离线恢复路径：本地库秒开 + 尽力刷新）
        Task { [weak self] in
            self?.onConnected()
        }
    }

    /// 启动/重连后恢复在途消息（仅 SENDING；SEND_FAILED 留给用户手动重发）
    private func resendPendingOnBoot() {
        for e in store.allPending() {
            if now() - e.sendTime > Self.ackTimeoutMs {
                store.setStatusByMid(e.mid, MsgStatus.SEND_FAILED)
                continue
            }
            deliver(e)
        }
    }

    func stop() {
        ws?.stop()
        ws = nil
        tickTask?.cancel()
        tickTask = nil
        ownerId = ""
    }

    /// 登出清理（对齐安卓 clearAuth）：停引擎 + 清游标 + 清本地库（换账号不串库）
    func signOutCleanup() {
        let id = ownerId
        stop()
        guard !id.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: "nexlink.syncSeq_\(id)")
        UserDefaults.standard.removeObject(forKey: "nexlink.syncStatusTime_\(id)")
        store.clearAll()
    }

    private func startWs() {
        guard ws == nil else { return }
        let client = WsClient { [weak self] in
            guard let self, !self.ownerId.isEmpty else { return nil }
            return HttpClient.shared.credentialProvider()
        }
        client.onEvent = { [weak self] event in self?.handleWsEvent(event) }
        ws = client
        client.start()
    }

    private func handleWsEvent(_ event: WsClient.Event) {
        switch event {
        case .connected:
            wsConnected.send(true)
            onConnected()
        case .disconnected:
            wsConnected.send(false)
        case .authExpired:
            // 登录态彻底失效：清凭据（UI 由 Session 监听驱动回登录页——M2 简版直接置 offline）
            wsConnected.send(false)
        case .forceQuit:
            // FORCE_QUIT：服务端精确投递 appId:clientType，收到即被踢
            AuthService.shared.logout()
            wsConnected.send(false)
        case .proto(let msg):
            Task { [weak self] in await self?.handleProto(msg) }
        }
    }

    private func handleProto(_ msg: Messages.PProtoMsg) async {
        switch msg.msgType {
        case Messages.MT_CHAT:
            if let chats = msg.chatsMsg, let h = msg.header {
                await onChatFrame(outer: msg, chats: chats, header: h)
            }
        case Messages.MT_NOTIFY:
            if let n = msg.notifyMsg { await onNotify(type: n.msgType, json: n.jsonParam) }
        case Messages.MT_EVENT:
            // 好友申请等事件（M3 接 eventSync；M2 忽略）
            break
        default: break
        }
    }

    private func onNotify(type: Int, json: String) async {
        switch type {
        case Messages.N_SERVER_ACK:
            // 发送 ACK：contextId 回填 sid/seq 置已送达（对齐安卓 N_SERVER_ACK 分支）
            let j = json.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            guard let j else { return }
            let jr = JsonRow(j)
            let ctx = jr.str("contextId") ?? ""
            guard !ctx.isEmpty else { return }
            await ackMessage(contextId: ctx,
                             sid: jr.str("messageId") ?? "",
                             seq: jr.int64("sequence") ?? 0)
        case Messages.N_NEW_MSG:
            // 精准拉取：只同步被更新的会话（2026-12-13 决议：不再全量 syncAll）
            let j = json.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            guard let j else { await syncAll(refreshAvatars: false); return }
            let jr = JsonRow(j)
            let conv = jr.str("conversationId", "sessionId") ?? ""
            if !conv.isEmpty {
                try? await syncConversation(convId: conv, topicId: jr.str("topicId"))
                reloadConversations()
            } else {
                await syncAll(refreshAvatars: false)
            }
        case Messages.N_CHAT_STATUS:
            // 状态即时通知：M2 靠 60s tick 的 statusSync 对账兜底
            break
        case Messages.N_VOIP:
            // 通话实时信令 invite/accept/reject/cancel/hangup/busy（+typing 指示器 M5 不做 UI）。
            // ⚠️ 2026-12-12 安卓踩过的坑：这里漏分发 → PC 打过来毫无反应。
            let sig = CallManager.Signal.parse(json)
            if !sig.action.isEmpty && sig.action != "typing" {
                await CallManager.shared.onSignal(
                    action: sig.action, callId: sig.callId, from: sig.from,
                    fromName: sig.fromName, channel: sig.channel,
                    callType: sig.callType, ts: sig.ts)
            }
        case Messages.N_FORCE_QUIT:
            AuthService.shared.logout()
            wsConnected.send(false)
        default: break
        }
    }

    /// WS 聊天帧 → 本地实体（逐行对齐安卓 onChatFrame：header/sender 缺失直接丢弃）
    private func onChatFrame(outer: Messages.PProtoMsg, chats: Messages.PChatsMsg,
                             header: Messages.PHeader) async {
        guard let sender = header.sender else { return }
        let senderId = sender.senderId
        var e = MessageEntity(
            sid: header.messageId,
            contextId: header.contextId.isEmpty
                ? UUID().uuidString.replacingOccurrences(of: "-", with: "")
                : header.contextId,
            conversationId: convIdOf(chats, header: header, senderId: senderId),
            topicId: chats.topicId,
            chatType: chats.chatType,
            senderId: senderId,
            senderName: header.sender?.senderName ?? "",
            receiverId: header.receiver?.receiverId ?? "",
            receiverType: header.receiver?.type ?? 1,
            contentType: chats.contentType,
            sendTime: header.sendTime > 0 ? header.sendTime : now(),
            status: MsgStatus.SENT,
            direction: senderId == ownerId ? 1 : 0)
        guard !e.conversationId.isEmpty, e.sendTime > 0 else { return }
        e = MsgCodec.fillContentFromWire(e, chats: chats)
        await ingest(e, fromWs: true)
    }

    /// WS 帧的 conversationId：chatType 决定（逐行对齐安卓 ChatEngine.onChatFrame）
    private func convIdOf(_ chats: Messages.PChatsMsg, header: Messages.PHeader, senderId: String) -> String {
        switch chats.chatType {
        case Messages.CHAT_P2G, Messages.CHAT_FORUM:
            return header.receiver?.receiverId ?? ""
        default:
            // P2P：Java String.hashCode 拼接（跨端契约！p2p:{h1}:{h2} 降序）
            let me = ownerId
            return MsgCodec.p2pConversationId(senderId, header.receiver?.receiverId ?? me)
        }
    }

    // MARK: - WS 通后/登录后的全量同步

    func onConnected() {
        let v = syncVersion + 1
        guard !syncRunning else { return }
        syncVersion = v
        syncRunning = true
        Task { [weak self] in
            defer { self?.syncRunning = false }
            await self?.syncAll(refreshAvatars: true)
        }
    }

    private func syncAll(refreshAvatars: Bool) async {
        let me = ownerId
        guard !me.isEmpty else { return }

        // 0. 偏好回灌（先跑一次，再在会话建齐后补跑——对齐安卓两段式）
        await applyServerPrefs()

        // 0. 社区发现：user-forum-map/list 是社区会话的唯一入口
        var forumReadSeq: [String: Int64] = [:]
        if let maps = try? await MsgApi.userForumMaps(userId: me) {
            for m in maps {
                guard let fid = m.forumId, !fid.isEmpty else { continue }
                forumReadSeq[fid] = m.readSeq
                if store.conversationById(fid) == nil {
                    store.upsertConversation(ConversationEntity(
                        sessionId: fid,
                        type: ConvType.FORUM,
                        peerId: fid,
                        peerName: "社区 \(fid.suffix(6))",
                        lastMsgTime: m.joinTime ?? 0,
                        maxSeq: 0,
                        updatedAt: now()))
                }
            }
        }

        // 1. 写扩散（P2P/群 per-user 流）
        await syncUserStream()
        // 1.1 消息状态对账
        await syncStatuses()
        // 2. 群/社区会话读扩散
        for c in store.allConversations() where c.type == ConvType.GROUP || c.type == ConvType.FORUM {
            guard syncVersion > 0, !Task.isCancelled else { break }
            try? await syncConversation(convId: c.sessionId, topicId: nil)
        }
        // 3. 未读校准：社区按 readSeq 直接 SET；P2P/群按服务端权威计数
        for (fid, rs) in forumReadSeq {
            guard let c = store.conversationById(fid) else { continue }
            let target = max(0, Int(c.maxSeq - rs))
            if c.unreadCount != target { store.setUnreadCount(fid, target) }
        }
        for c in store.allConversations() where c.type != ConvType.FORUM {
            if let target = try? await MsgApi.unreadCount(ownerId: me, conversationId: c.sessionId) {
                let t = Int(target)
                if c.unreadCount != t { store.setUnreadCount(c.sessionId, t) }
            }
        }
        // 4. peer 资料回源（好友列表入库 + 逐会话查服务端）
        await backfillFriends()
        for c in store.allConversations() where !c.peerId.isEmpty {
            await resolvePeerInfo(convId: c.sessionId, type: c.type, peerId: c.peerId,
                                  forceRefresh: refreshAvatars)
        }
        // 4.1 社区名兜底覆盖在 resolvePeerInfo 中（forum 走 userByOpenId 拉不到则保底名）
        // 4.5 偏好回灌补跑（0 步跑在会话落库前会空转，会话齐后再跑一次才一致）
        await applyServerPrefs()
        // 5. 自己的资料回源（昵称/头像）
        if let s = try? await MsgApi.userByOpenId(me), !s.name.isEmpty || !s.avatar.isEmpty {
            var u = store.userById(me) ?? UserEntity(openId: me)
            if !s.name.isEmpty { u.name = s.name }
            if !s.avatar.isEmpty { u.avatar = s.avatar }
            store.upsertUser(u)
        }
        reloadConversations()
    }

    /// 置顶/免打扰回灌：topList[{accountId,type:1单聊/4群/7社区}] + 三个 disturbList
    private func applyServerPrefs() async {
        guard let prefs = try? await MsgApi.serverPrefs() else { return }
        for c in store.allConversations() {
            let peer = c.peerId.isEmpty ? c.sessionId : c.peerId
            let srvType = c.type == ConvType.GROUP ? Messages.U_GROUP
                : (c.type == ConvType.FORUM ? Messages.U_FORUM : Messages.U_NORMAL)
            let shouldPin = prefs.topTypes[peer] == srvType
            let shouldDnd: Bool
            switch c.type {
            case ConvType.GROUP: shouldDnd = prefs.groupDisturb.contains(peer)
            case ConvType.FORUM: shouldDnd = prefs.forumDisturb.contains(peer)
            default: shouldDnd = prefs.userDisturb.contains(peer)
            }
            if c.isPinned != shouldPin || c.isDoNotDisturb != shouldDnd {
                var next = c
                next.isPinned = shouldPin
                next.isDoNotDisturb = shouldDnd
                store.updateConversationFields(next)
            }
        }
        reloadConversations()
    }

    /// 好友列表入库（头像/名称解析的缓存基础，对齐 PC backfillFriendProfiles）
    private func backfillFriends() async {
        guard let friends = try? await MsgApi.friendList() else { return }
        for f in friends where !f.openId.isEmpty {
            var u = store.userById(f.openId) ?? UserEntity(openId: f.openId)
            if !f.name.isEmpty { u.name = f.name }
            if !f.avatar.isEmpty { u.avatar = f.avatar }
            u.isFriend = true
            store.upsertUser(u)
        }
    }

    // MARK: - 写扩散同步

    private func syncUserStream() async {
        let me = ownerId
        // 首次全量回填（startSeq=0）不计红点（历史消息 readFlag 未落，与 PC 同口径）
        var countUnread = syncSeq != "0"
        while !Task.isCancelled {
            guard let p = try? await MsgApi.userSync(userId: me, startSeq: syncSeq) else { return }
            for row in p.msgList {
                if let e = MsgCodec.fromRow(row, ownerId: me) {
                    await ingest(e, countUnread: countUnread)
                }
            }
            if !p.hasMore { break }
            guard let next = p.nextSeq, !next.isEmpty, next != syncSeq else { break }
            syncSeq = next
            countUnread = true   // 首页之后都是增量
        }
    }

    /// 消息状态对账：按 (updateTime,userSeq) 复合游标增量拉，全部翻页拉完才推进水位
    private func syncStatuses() async {
        let me = ownerId
        var cursorTime = syncStatusTime
        if cursorTime <= 0 {
            cursorTime = now()
            syncStatusTime = cursorTime
        }
        var cursorSeq: Int64 = 0
        while !Task.isCancelled {
            guard let p = try? await MsgApi.statusSync(userId: me, cursorTime: cursorTime, cursorSeq: cursorSeq) else { return }
            await applyStatusRows(p.msgList)
            if !p.hasMore {
                if let nt = p.nextTime, nt > syncStatusTime { syncStatusTime = nt }
                return
            }
            guard let nt = p.nextTime else { return }
            cursorTime = nt
            cursorSeq = p.nextSeq ?? 0
        }
    }

    /// 状态行落库：按 sid 单调升级（撤回/删除 > 已读），对端已读的接收消息按条数减红点
    private func applyStatusRows(_ rows: [MsgRow]) async {
        var reduces: [String: Int] = [:]
        for row in rows {
            guard let sid = row.sid, let convId = row.conversationId, !sid.isEmpty else { continue }
            let newStatus: Int = {
                if row.withdrawFlag { return MsgStatus.WITHDRAWN }
                if row.deleteFlag { return MsgStatus.DELETED }
                if row.readFlag { return MsgStatus.READ }
                return -1
            }()
            guard newStatus >= 0, let existing = store.messageBySid(sid) else { continue }
            guard newStatus > existing.status else { continue }
            var next = existing
            next.status = newStatus
            store.updateMessage(next)
            if newStatus == MsgStatus.READ && existing.status == MsgStatus.SENT && existing.direction == 0 {
                reduces[convId, default: 0] += 1
            }
        }
        for (convId, n) in reduces {
            guard let c = store.conversationById(convId) else { continue }
            let target = max(0, c.unreadCount - n)
            if target != c.unreadCount { store.setUnreadCount(convId, target) }
        }
    }

    // MARK: - 会话级读扩散

    func syncConversation(convId: String, topicId: String?) async {
        guard let conv = store.conversationById(convId) else { return }
        let me = ownerId
        var cursor = conv.maxSeq
        // 本地 maxSeq=0 表示首次拉全量历史，与 PC 一致不计未读
        var countUnread = cursor > 0
        while !Task.isCancelled {
            guard let p = try? await MsgApi.sessionBySeq(userId: me, conversationId: convId,
                                                         startSeq: cursor, topicId: topicId) else { return }
            if p.msgList.isEmpty { break }
            for row in p.msgList {
                if let e = MsgCodec.fromRow(row, ownerId: me) {
                    await ingest(e, countUnread: countUnread)
                }
            }
            let maxIncoming = p.msgList.compactMap { Int64($0.sequence ?? "") }.max() ?? 0
            if maxIncoming > cursor {
                cursor = maxIncoming
                store.advanceMaxSeq(convId, maxIncoming)
            }
            if !p.hasMore { break }
            countUnread = true
        }
    }

    // MARK: - ingest（幂等合并 + 会话更新，对齐安卓 ChatEngine.ingest）

    func ingest(_ e: MessageEntity, fromWs: Bool = false, countUnread: Bool = true) async {
        guard !e.conversationId.isEmpty, e.sendTime > 0 else { return }
        if let existing = findExisting(e) {
            var merged = existing
            if !e.sid.isEmpty && merged.sid.isEmpty { merged.sid = e.sid }
            if e.sequence > merged.sequence { merged.sequence = e.sequence }
            if e.userSeq > merged.userSeq { merged.userSeq = e.userSeq }
            // 状态单调升级：重拉副本带回他端已读（只对收到的消息生效）
            if e.direction == 0 && e.status == MsgStatus.READ && merged.status == MsgStatus.SENT {
                merged.status = MsgStatus.READ
            }
            if e.status == MsgStatus.WITHDRAWN || e.status == MsgStatus.DELETED {
                merged.status = e.status
            }
            if merged != existing { store.updateMessage(merged) }
            return
        }
        store.insertMessage(e)
        updateConversationOnNewMsg(e, countUnread: countUnread)
    }

    private func findExisting(_ e: MessageEntity) -> MessageEntity? {
        if !e.sid.isEmpty, let m = store.messageBySid(e.sid) { return m }
        if !e.contextId.isEmpty, let m = store.messageByContextId(e.conversationId, e.contextId) { return m }
        return nil
    }

    /// 未读计数口径（对齐 PC OfflineMessageHandler）：
    /// 只有「增量同步 / WS 实时」才计；首次全量回填不计；服务端 readFlag 的不计；打开中的会话不计。
    private func updateConversationOnNewMsg(_ e: MessageEntity, countUnread: Bool) {
        let isMine = e.direction == 1
        let alreadyRead = e.status == MsgStatus.READ
        let shouldCount = countUnread && !isMine && !alreadyRead
        let type = MsgCodec.convTypeOf(e.chatType)
        let peerId: String
        switch type {
        case ConvType.GROUP, ConvType.FORUM: peerId = e.conversationId
        default: peerId = isMine ? e.receiverId : e.senderId
        }
        let isActive = activeConv == e.conversationId
        if let cur = store.conversationById(e.conversationId) {
            let newer = e.sendTime >= cur.lastMsgTime
            var next = cur
            if newer { next.lastMsgTime = e.sendTime; next.lastMsgSummary = MsgCodec.summary(e) }
            if shouldCount && !isActive { next.unreadCount = cur.unreadCount + 1 }
            next.maxSeq = max(cur.maxSeq, e.sequence)
            if cur.peerName.isEmpty { next.peerName = defaultPeerName(type, e) }
            next.updatedAt = now()
            store.updateConversationFields(next)
        } else {
            store.upsertConversation(ConversationEntity(
                sessionId: e.conversationId,
                type: type,
                peerId: peerId,
                peerName: defaultPeerName(type, e),
                lastMsgTime: e.sendTime,
                lastMsgSummary: MsgCodec.summary(e),
                unreadCount: (shouldCount && !isActive) ? 1 : 0,
                maxSeq: e.sequence,
                updatedAt: e.sendTime))
            if !peerId.isEmpty {
                Task { await resolvePeerInfo(convId: e.conversationId, type: type, peerId: peerId,
                                             forceRefresh: false) }
            }
        }
    }

    private func defaultPeerName(_ type: Int, _ e: MessageEntity) -> String {
        switch type {
        case ConvType.GROUP: return "群聊 \(e.conversationId.suffix(6))"
        case ConvType.FORUM: return "社区 \(e.conversationId.suffix(6))"
        default: return e.senderName.isEmpty ? String(e.senderId.suffix(8)) : e.senderName
        }
    }

    /// peer 资料回源：服务端查 → users 表入库 → 会话名/头像覆盖
    private func resolvePeerInfo(convId: String, type: Int, peerId: String, forceRefresh: Bool) async {
        if type == ConvType.FORUM { return }   // 社区名走 forumById（M3 接入，先保底名）
        let infoOpt = try? await MsgApi.userByOpenId(peerId)
        guard let info = infoOpt else { return }
        var u = store.userById(peerId) ?? UserEntity(openId: peerId)
        if !info.name.isEmpty { u.name = info.name }
        if !info.avatar.isEmpty { u.avatar = info.avatar }
        store.upsertUser(u)
        if let c = store.conversationById(convId) {
            var next = c
            if !info.name.isEmpty { next.peerName = info.name }
            if !info.avatar.isEmpty { next.avatar = info.avatar }
            if next.peerName != c.peerName || next.avatar != c.avatar {
                store.updateConversationFields(next)
            }
        }
    }

    // MARK: - UI 支撑

    func reloadConversations() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.conversations = self.store.allConversations()
        }
    }

    /// 打开会话时调用：本地红点清零 + 服务端已读上报
    func markRead(_ convId: String) {
        guard let c = store.conversationById(convId) else { return }
        if c.unreadCount != 0 {
            var next = c
            next.unreadCount = 0
            store.updateConversationFields(next)
            reloadConversations()
        }
        Task {
            try? await MsgApi.conversationReadUser(ownerId: ownerId, conversationId: convId)
            if c.type == ConvType.FORUM {
                try? await MsgApi.conversationReadSession(userId: ownerId, conversationId: convId)
            }
        }
    }

    // MARK: - 60s tick（多端一致兜底：userStream + statusSync + 社区读扩散）

    private func ensureTickLoop() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, !self.ownerId.isEmpty, !self.syncRunning else { continue }
                await self.runTick()
            }
        }
    }

    private func runTick() async {
        let me = ownerId
        // 写扩散增量（try? 逐条：单步失败不拖垮本轮其余步骤）
        var countUnread = syncSeq != "0"
        while !Task.isCancelled {
            guard let p = try? await MsgApi.userSync(userId: me, startSeq: syncSeq) else { break }
            for row in p.msgList {
                if let e = MsgCodec.fromRow(row, ownerId: me) {
                    await ingest(e, countUnread: countUnread)
                }
            }
            if !p.hasMore { break }
            guard let next = p.nextSeq, !next.isEmpty, next != syncSeq else { break }
            syncSeq = next
            countUnread = true
        }
        // 状态对账
        await syncStatuses()
        // 社区读扩散（不逐群 by-seq，447 群太重——2026-12-13 决议）
        for c in store.allConversations() where c.type == ConvType.FORUM {
            try? await syncConversation(convId: c.sessionId, topicId: nil)
        }
        // 偏好回灌（多端置顶/免打扰漂移兜底）
        await applyServerPrefs()
        // ACK 巡检：30s 未确认置失败（对齐安卓 ackWatchdogLoop 的 5s 轮询，这里 60s tick 兜底）
        ackWatchdogPass()
        reloadConversations()
    }

    // MARK: - 发送链路（M3，逐行对齐安卓 ChatEngine 910-1290）

    /// ACK 超时（安卓 ACK_TIMEOUT_MS 同值）
    private static let ackTimeoutMs: Int64 = 30_000

    func sendText(_ conv: ConversationEntity, _ text: String,
                  atUsers: [String] = [], citeId: String = "", citeContent: String = "",
                  topicId: String = "") {
        var e = baseOutgoing(conv, topicId)
        e.contentType = Messages.T_TEXT
        e.text = text
        if let d = try? JSONSerialization.data(withJSONObject: atUsers) {
            e.atUsers = String(data: d, encoding: .utf8) ?? ""
        }
        e.citeMessageId = citeId
        e.citeContent = citeContent
        sendLocal(e)
    }

    // MARK: - 媒体发送（M4，对齐安卓 ChatEngine.sendImage/sendVoice/sendVideo/sendFile）

    /// 图片：thumbUrl = 原图 URL（安卓 sendImage 同语义，列表直用原图）
    func sendImage(_ conv: ConversationEntity, url: String, name: String, size: String, topicId: String = "") {
        var e = baseOutgoing(conv, topicId)
        e.contentType = Messages.T_IMAGE
        e.mediaUrl = url; e.mediaName = name; e.mediaSize = size
        e.thumbUrl = url
        sendLocal(e)
    }

    func sendVoice(_ conv: ConversationEntity, url: String, durationSec: String, size: String, topicId: String = "") {
        var e = baseOutgoing(conv, topicId)
        e.contentType = Messages.T_VOICE
        e.mediaUrl = url; e.duration = durationSec; e.mediaSize = size
        sendLocal(e)
    }

    /// 视频：thumb = PC 大遮罩（480px 级），miniThumb = 移动端小遮罩（160px 级，jsonParam 承载）
    func sendVideo(_ conv: ConversationEntity, url: String, thumb: String, name: String, size: String,
                   miniThumb: String = "", topicId: String = "") {
        var e = baseOutgoing(conv, topicId)
        e.contentType = Messages.T_VIDEO
        e.mediaUrl = url; e.thumbUrl = thumb; e.miniThumbUrl = miniThumb
        e.mediaName = name; e.mediaSize = size
        sendLocal(e)
    }

    func sendFile(_ conv: ConversationEntity, url: String, name: String, size: String, topicId: String = "") {
        var e = baseOutgoing(conv, topicId)
        e.contentType = Messages.T_FILE
        e.mediaUrl = url; e.mediaName = name; e.mediaSize = size
        sendLocal(e)
    }

    // MARK: - 上传编排（上传成功即发送；失败置 mediaError 上浮，不阻塞 UI 线程——军规矩）

    /// 文件入口选到视频自动改发视频消息（对齐安卓 isVideoFile 分型）
    static func isVideoFile(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp4", "mov", "webm", "mkv", "3gp", "avi"].contains(ext)
    }

    func uploadAndSendImage(_ conv: ConversationEntity, data: Data, name: String, topicId: String = "") {
        Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await MsgApi.upload(data, name: name, mime: "image/jpeg")
                self.sendImage(conv, url: url, name: name, size: "\(data.count)", topicId: topicId)
            } catch {
                self.mediaError = "图片发送失败：\(error.localizedDescription)"
            }
        }
    }

    func uploadAndSendVideo(_ conv: ConversationEntity, data: Data, name: String,
                            thumbs: (big: Data, mini: Data)?, topicId: String = "") {
        Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await MsgApi.upload(data, name: name, mime: "video/mp4")
                // 遮罩上传失败不阻塞发送（接收端气泡退化占位，对齐安卓）
                var big = ""; var mini = ""
                if let thumbs {
                    big = (try? await MsgApi.upload(thumbs.big, name: "vthumb.jpg", mime: "image/jpeg")) ?? ""
                    mini = (try? await MsgApi.upload(thumbs.mini, name: "vthumb_s.jpg", mime: "image/jpeg")) ?? ""
                }
                self.sendVideo(conv, url: url, thumb: big, name: name,
                               size: "\(data.count)", miniThumb: mini, topicId: topicId)
            } catch {
                self.mediaError = "视频发送失败：\(error.localizedDescription)"
            }
        }
    }

    func uploadAndSendFile(_ conv: ConversationEntity, data: Data, name: String, topicId: String = "") {
        Task { [weak self] in
            guard let self else { return }
            do {
                if Self.isVideoFile(name) {
                    let thumbs = await MediaKit.videoThumbnails(data)
                    self.uploadAndSendVideo(conv, data: data, name: name, thumbs: thumbs, topicId: topicId)
                    return
                }
                let url = try await MsgApi.upload(data, name: name, mime: "application/octet-stream")
                self.sendFile(conv, url: url, name: name, size: "\(data.count)", topicId: topicId)
            } catch {
                self.mediaError = "文件发送失败：\(error.localizedDescription)"
            }
        }
    }

    func uploadAndSendVoice(_ conv: ConversationEntity, data: Data, durationSec: String, topicId: String = "") {
        Task { [weak self] in
            guard let self else { return }
            do {
                let url = try await MsgApi.upload(data, name: "voice.aac", mime: "audio/aac")
                self.sendVoice(conv, url: url, durationSec: durationSec,
                               size: "\(data.count)", topicId: topicId)
            } catch {
                self.mediaError = "语音发送失败：\(error.localizedDescription)"
            }
        }
    }

    /// 出站消息基底（对齐安卓 baseOutgoing）：contextId=UUID 无连字符、社区 topicId=会话 id
    private func baseOutgoing(_ conv: ConversationEntity, _ topicIdOverride: String = "") -> MessageEntity {
        var e = MessageEntity()
        e.contextId = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        e.conversationId = conv.sessionId
        e.chatType = conv.type == ConvType.GROUP ? Messages.CHAT_P2G
            : (conv.type == ConvType.FORUM ? Messages.CHAT_FORUM : Messages.CHAT_P2P)
        e.senderId = ownerId
        e.senderName = userName()
        e.senderType = Messages.U_NORMAL
        e.receiverId = conv.peerId
        e.receiverType = conv.type == ConvType.GROUP ? Messages.U_GROUP
            : (conv.type == ConvType.FORUM ? Messages.U_FORUM : Messages.U_NORMAL)
        // 社区频道消息：topicId 必须是频道 ID（"forumId:频道名"），不能拿会话 ID 充数
        if !topicIdOverride.isEmpty {
            e.topicId = topicIdOverride
        } else if conv.type == ConvType.FORUM {
            e.topicId = conv.sessionId
        }
        e.sendTime = now()
        e.direction = 1
        e.status = MsgStatus.SENDING
        return e
    }

    private func userName() -> String {
        HttpClient.shared.credentialProvider()?.userName ?? ""
    }

    private func sendLocal(_ e0: MessageEntity) {
        var e = e0
        store.insertMessage(e)
        e.mid = store.messageByContextId(e.conversationId, e.contextId)?.mid ?? 0
        touchConversationForOutgoing(e)
        deliver(e)
        notifyUi(e.conversationId)
    }

    /// 自己发消息：会话时间/摘要前推（不增未读）
    private func touchConversationForOutgoing(_ e: MessageEntity) {
        guard var cur = store.conversationById(e.conversationId) else { return }
        cur.lastMsgTime = e.sendTime
        cur.lastMsgSummary = MsgCodec.summary(e)
        cur.updatedAt = now()
        store.updateConversationFields(cur)
        reloadConversations()
    }

    /// WS 优先，REST 兜底（对齐安卓 deliver）
    private func deliver(_ e: MessageEntity) {
        let content = ChatEngine.buildFrame(e)
        if let ws, ws.isConnected {
            if ws.send(content) { return }   // 等 ACK（watchdog 30s 兜底置失败）
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await MsgApi.restSend(e)
                await self.ackMessage(contextId: e.contextId, sid: "", seq: 0)
            } catch {
                await self.markFailed(e.contextId)
            }
        }
    }

    /// 出站帧组装（对齐安卓 buildFrame：PChatsMsg 全内容编码 + PHeader）。
    /// static 纯函数：只读 e 字段，L0 黄金字节测试直接调用。
    static func buildFrame(_ e: MessageEntity, messageId: String? = nil) -> Messages.PProtoMsg {
        let atUsers: [String] = {
            guard let d = e.atUsers.data(using: .utf8),
                  let arr = try? JSONSerialization.jsonObject(with: d) as? [String] else { return [] }
            return arr
        }()
        var chats = Messages.PChatsMsg()
        chats.chatType = e.chatType
        chats.topicId = e.topicId
        chats.citeMessageId = e.citeMessageId
        chats.citeMessageContent = e.citeContent
        chats.contentType = e.contentType
        switch e.contentType {
        case Messages.T_TEXT:
            chats.textContent = Messages.WText(text: e.text, atUsers: atUsers)
        case Messages.T_IMAGE:
            chats.imageContent = Messages.WImage(imageUrl: e.mediaUrl, imageName: e.mediaName, imageSize: e.mediaSize)
        case Messages.T_VOICE:
            chats.voiceContent = Messages.WVoice(voiceUrl: e.mediaUrl, duration: e.duration, voiceSize: e.mediaSize)
        case Messages.T_VIDEO:
            var v = Messages.WVideo()
            v.videoUrl = e.mediaUrl; v.thumbUrl = e.thumbUrl
            v.videoName = e.mediaName; v.videoSize = e.mediaSize
            if !e.miniThumbUrl.isEmpty {
                v.jsonParam = "{\"miniThumbUrl\":\"\(e.miniThumbUrl)\"}"
            }
            chats.videoContent = v
        case Messages.T_FILE:
            chats.fileContent = Messages.WFile(fileUrl: e.mediaUrl, fileName: e.mediaName, fileSize: e.mediaSize)
        case Messages.T_FACE:
            chats.faceContent = Messages.WFace(faceName: e.faceName)
        case Messages.T_GEO:
            chats.geoContent = Messages.WGeo(title: e.locTitle, desc: e.locDesc, latitude: e.lat, longitude: e.lng)
        case Messages.T_VOIP:
            chats.voipContent = MsgCodec.voipFromJson(e.jsonContent)
            chats.jsonContent = e.jsonContent
        default:
            if !e.text.isEmpty { chats.textContent = Messages.WText(text: e.text) }
        }
        var msg = Messages.PProtoMsg()
        msg.msgType = Messages.MT_CHAT
        // messageId 出站唯一（安卓同语义）；测试注入固定值锁帧
        msg.header = Messages.PHeader(
            messageId: messageId ?? UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            sender: Messages.PSender(type: Messages.U_NORMAL, senderId: e.senderId, senderName: e.senderName),
            receiver: Messages.PReceiver(type: e.receiverType, receiverId: e.receiverId, receiverName: e.receiverId),
            contextId: e.contextId,
            sendTime: e.sendTime)
        msg.chatsMsg = chats
        return msg
    }

    /// 服务端 ACK / REST 成功回执：按 contextId 回填 sid/seq 置已送达
    func ackMessage(contextId: String, sid: String, seq: Int64) async {
        guard let e = findPending(contextId) else { return }
        store.ackByContextId(e.conversationId, contextId, sid, seq)
        if let updated = store.messageByContextId(e.conversationId, contextId),
           updated.status == MsgStatus.SENT {
            notifyUi(e.conversationId)
        }
    }

    private func findPending(_ contextId: String) -> MessageEntity? {
        // contextId 全局唯一（UUID），按在途列表找（不依赖 convId 反查）
        store.allPending().first { $0.contextId == contextId }
    }

    func markFailed(_ contextId: String) {
        guard let e = findPending(contextId) else { return }
        store.setStatusByMid(e.mid, MsgStatus.SEND_FAILED)
        notifyUi(e.conversationId)
    }

    /// ACK 巡检：30s 未确认置失败（对齐安卓 ackWatchdogLoop；挂在 tick 循环里跑，M3 简化为每次 tick 顺带巡检）
    func ackWatchdogPass() {
        let cutoff = now() - Self.ackTimeoutMs
        for e in store.allPending() where e.sendTime < cutoff {
            store.setStatusByMid(e.mid, MsgStatus.SEND_FAILED)
            notifyUi(e.conversationId)
        }
    }

    /// 重发（复用原 contextId：直接重新 deliver，替换原气泡）
    func resend(_ e: MessageEntity) {
        var r = e
        r.status = MsgStatus.SENDING
        r.sendTime = now()
        store.updateMessage(r)
        deliver(r)
        notifyUi(r.conversationId)
    }

    /// 撤回（返回 nil=成功；否则错误文案，对齐安卓 withdraw）
    func withdraw(_ e: MessageEntity) async -> String? {
        do {
            try await MsgApi.withdrawMsg(userId: ownerId, sid: e.sid)
            store.setStatusBySid(e.sid, MsgStatus.WITHDRAWN)
            refreshConvSummary(e.conversationId)
            reloadConversations()
            return nil
        } catch let err as ApiError {
            return err.userMessage
        } catch {
            return "撤回失败"
        }
    }

    func deleteLocally(_ e: MessageEntity) {
        store.setStatusBySid(e.sid, MsgStatus.DELETED)
        refreshConvSummary(e.conversationId)
        reloadConversations()
    }

    private func refreshConvSummary(_ convId: String) {
        guard let last = store.lastMessageByConv(convId), let c = store.conversationById(convId) else { return }
        var next = c
        next.lastMsgSummary = MsgCodec.summary(last)
        next.lastMsgTime = last.sendTime
        store.updateConversationFields(next)
    }

    /// UI 通知（聊天页消息流 + 会话列表）
    let uiEvents = PassthroughSubject<String, Never>()   // conversationId
    private func notifyUi(_ convId: String) {
        DispatchQueue.main.async { [weak self] in
            self?.uiEvents.send(convId)
            self?.reloadConversations()
        }
    }

    private func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
