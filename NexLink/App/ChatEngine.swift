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
    /// 当前打开的聊天页会话 id（打开时不计未读，对齐安卓 activeConv）
    var activeConv: String = ""

    private let store: SQLiteStore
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
        // WS 未通时也先拉一轮（离线恢复路径：本地库秒开 + 尽力刷新）
        Task { [weak self] in
            self?.onConnected()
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
        reloadConversations()
    }

    private func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
