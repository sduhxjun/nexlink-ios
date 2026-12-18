import Foundation
import SQLite3

/// 本地持久化（M2，对齐安卓 `db/ImDatabase.kt` Room 两表 schema）。
/// iOS16 目标下无 SwiftData，用 SQLite3 C API 薄封装（无第三方依赖）。
/// 军规矩落地：所有调用方在后台线程使用（ChatEngine 已全程 async/await 后台执行），
/// 打开方式 WAL + busy_timeout（PC 端同口径：读不阻塞写，写-写靠 3s 等待收敛）。
final class SQLiteStore {
    static let shared = try! SQLiteStore()

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "nexlink.sqlite")   // 单写者串行（SQLite 单文件单写）

    // MARK: - 打开与建表

    init() throws {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NexLink", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("nexlink.db").path

        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw StoreError.open(String(cString: sqlite3_errmsg(db)))
        }
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA busy_timeout=3000")
        exec("""
        CREATE TABLE IF NOT EXISTS messages (
            mid INTEGER PRIMARY KEY AUTOINCREMENT,
            sid TEXT DEFAULT '', contextId TEXT DEFAULT '', conversationId TEXT DEFAULT '',
            topicId TEXT DEFAULT '', chatType INTEGER DEFAULT 0,
            senderId TEXT DEFAULT '', senderName TEXT DEFAULT '', senderType INTEGER DEFAULT 1,
            receiverId TEXT DEFAULT '', receiverType INTEGER DEFAULT 1,
            contentType INTEGER DEFAULT 0, text TEXT DEFAULT '', atUsers TEXT DEFAULT '',
            mediaUrl TEXT DEFAULT '', mediaName TEXT DEFAULT '', mediaSize TEXT DEFAULT '',
            duration TEXT DEFAULT '', thumbUrl TEXT DEFAULT '', miniThumbUrl TEXT DEFAULT '',
            faceName TEXT DEFAULT '', faceUrl TEXT DEFAULT '',
            lat TEXT DEFAULT '', lng TEXT DEFAULT '', locTitle TEXT DEFAULT '', locDesc TEXT DEFAULT '',
            citeMessageId TEXT DEFAULT '', citeContent TEXT DEFAULT '',
            mergeJson TEXT DEFAULT '', jsonContent TEXT DEFAULT '',
            sequence INTEGER DEFAULT 0, userSeq INTEGER DEFAULT 0, sendTime INTEGER DEFAULT 0,
            status INTEGER DEFAULT 0, direction INTEGER DEFAULT 0
        )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_messages_sid ON messages(sid)")
        exec("CREATE INDEX IF NOT EXISTS idx_messages_context ON messages(contextId)")
        exec("CREATE INDEX IF NOT EXISTS idx_messages_conv_time ON messages(conversationId, sendTime)")
        exec("""
        CREATE TABLE IF NOT EXISTS conversations (
            sessionId TEXT PRIMARY KEY,
            type INTEGER DEFAULT 0, peerId TEXT DEFAULT '', peerName TEXT DEFAULT '', avatar TEXT DEFAULT '',
            lastMsgTime INTEGER DEFAULT 0, lastMsgSummary TEXT DEFAULT '',
            unreadCount INTEGER DEFAULT 0, isPinned INTEGER DEFAULT 0, isDoNotDisturb INTEGER DEFAULT 0,
            draftMsg TEXT DEFAULT '', maxSeq INTEGER DEFAULT 0, updatedAt INTEGER DEFAULT 0
        )
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS users (
            openId TEXT PRIMARY KEY,
            name TEXT DEFAULT '', avatar TEXT DEFAULT '', phone TEXT DEFAULT '', mail TEXT DEFAULT '',
            description TEXT DEFAULT '', remark TEXT DEFAULT '', status INTEGER DEFAULT 0, isFriend INTEGER DEFAULT 0
        )
        """)
        // AI 问答会话（M6，对齐安卓 Room v3 ai_sessions/ai_messages schema）
        exec("""
        CREATE TABLE IF NOT EXISTS ai_sessions (
            sessionId TEXT PRIMARY KEY,
            title TEXT DEFAULT '', model TEXT DEFAULT '',
            createTime INTEGER DEFAULT 0, updateTime INTEGER DEFAULT 0
        )
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS ai_messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            sessionId TEXT DEFAULT '', role TEXT DEFAULT 'user',
            text TEXT DEFAULT '', seq INTEGER DEFAULT 0, createTime INTEGER DEFAULT 0
        )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_ai_messages_session ON ai_messages(sessionId, seq)")
    }

    deinit { sqlite3_close(db) }

    enum StoreError: Error { case open(String) }

    private func exec(_ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    // MARK: - statement 帮助

    fileprivate final class Stmt {
        let p: OpaquePointer?
        init(_ db: OpaquePointer?, _ sql: String) { p = Self.prepare(db, sql) }
        deinit { sqlite3_finalize(p) }

        private static func prepare(_ db: OpaquePointer?, _ sql: String) -> OpaquePointer? {
            var out: OpaquePointer?
            sqlite3_prepare_v2(db, sql, -1, &out, nil)
            return out
        }
        var ok: Bool { p != nil }

        func bind(_ i: Int, _ s: String) { sqlite3_bind_text(p, Int32(i), s, -1, transient) }
        func bind(_ i: Int, _ v: Int64) { sqlite3_bind_int64(p, Int32(i), v) }
        func bind(_ i: Int, _ v: Int) { sqlite3_bind_int64(p, Int32(i), Int64(v)) }
        func bind(_ i: Int, _ v: Bool) { sqlite3_bind_int64(p, Int32(i), v ? 1 : 0) }

        func step() -> Bool { sqlite3_step(p) == SQLITE_ROW }
        func run() { sqlite3_step(p) }
        func int(_ col: Int) -> Int64 { sqlite3_column_int64(p, Int32(col)) }
        func str(_ col: Int) -> String {
            guard let c = sqlite3_column_text(p, Int32(col)) else { return "" }
            return String(cString: c)
        }
        func reset() { sqlite3_reset(p) }
    }

    private static let transient = unsafeBitCast(OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)

    // MARK: - 消息

    private static let msgCols = "mid, sid, contextId, conversationId, topicId, chatType, senderId, senderName, senderType, receiverId, receiverType, contentType, text, atUsers, mediaUrl, mediaName, mediaSize, duration, thumbUrl, miniThumbUrl, faceName, faceUrl, lat, lng, locTitle, locDesc, citeMessageId, citeContent, mergeJson, jsonContent, sequence, userSeq, sendTime, status, direction"

    private static func msgFrom(_ s: Stmt) -> MessageEntity {
        var e = MessageEntity()
        e.mid = s.int(0); e.sid = s.str(1); e.contextId = s.str(2); e.conversationId = s.str(3)
        e.topicId = s.str(4); e.chatType = Int(s.int(5)); e.senderId = s.str(6); e.senderName = s.str(7)
        e.senderType = Int(s.int(8)); e.receiverId = s.str(9); e.receiverType = Int(s.int(10))
        e.contentType = Int(s.int(11)); e.text = s.str(12); e.atUsers = s.str(13)
        e.mediaUrl = s.str(14); e.mediaName = s.str(15); e.mediaSize = s.str(16)
        e.duration = s.str(17); e.thumbUrl = s.str(18); e.miniThumbUrl = s.str(19)
        e.faceName = s.str(20); e.faceUrl = s.str(21); e.lat = s.str(22); e.lng = s.str(23)
        e.locTitle = s.str(24); e.locDesc = s.str(25)
        e.citeMessageId = s.str(26); e.citeContent = s.str(27); e.mergeJson = s.str(28); e.jsonContent = s.str(29)
        e.sequence = s.int(30); e.userSeq = s.int(31); e.sendTime = s.int(32)
        e.status = Int(s.int(33)); e.direction = Int(s.int(34))
        return e
    }

    func insertMessage(_ e: MessageEntity) {
        queue.sync {
            let s = Stmt(db, """
            INSERT INTO messages (sid, contextId, conversationId, topicId, chatType, senderId, senderName,
                senderType, receiverId, receiverType, contentType, text, atUsers, mediaUrl, mediaName, mediaSize,
                duration, thumbUrl, miniThumbUrl, faceName, faceUrl, lat, lng, locTitle, locDesc,
                citeMessageId, citeContent, mergeJson, jsonContent, sequence, userSeq, sendTime, status, direction)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """)
            guard s.ok else { return }
            let v: [(Int, Any)] = [
                (1, e.sid), (2, e.contextId), (3, e.conversationId), (4, e.topicId), (5, e.chatType),
                (6, e.senderId), (7, e.senderName), (8, e.senderType), (9, e.receiverId), (10, e.receiverType),
                (11, e.contentType), (12, e.text), (13, e.atUsers), (14, e.mediaUrl), (15, e.mediaName),
                (16, e.mediaSize), (17, e.duration), (18, e.thumbUrl), (19, e.miniThumbUrl),
                (20, e.faceName), (21, e.faceUrl), (22, e.lat), (23, e.lng), (24, e.locTitle), (25, e.locDesc),
                (26, e.citeMessageId), (27, e.citeContent), (28, e.mergeJson), (29, e.jsonContent),
                (30, e.sequence), (31, e.userSeq), (32, e.sendTime), (33, e.status), (34, e.direction),
            ]
            for (i, val) in v {
                if let str = val as? String { s.bind(i, str) }
                else if let i64 = val as? Int64 { s.bind(i, i64) }
                else if let i32 = val as? Int { s.bind(i, i32) }
                else if let b = val as? Bool { s.bind(i, b) }
            }
            s.run()
        }
    }

    func updateMessage(_ e: MessageEntity) {
        queue.sync {
            let s = Stmt(db, """
            UPDATE messages SET sid=?, contextId=?, conversationId=?, topicId=?, chatType=?, senderId=?,
                senderName=?, senderType=?, receiverId=?, receiverType=?, contentType=?, text=?, atUsers=?,
                mediaUrl=?, mediaName=?, mediaSize=?, duration=?, thumbUrl=?, miniThumbUrl=?, faceName=?,
                faceUrl=?, lat=?, lng=?, locTitle=?, locDesc=?, citeMessageId=?, citeContent=?, mergeJson=?,
                jsonContent=?, sequence=?, userSeq=?, sendTime=?, status=?, direction=?
            WHERE mid=?
            """)
            guard s.ok else { return }
            let v: [(Int, Any)] = [
                (1, e.sid), (2, e.contextId), (3, e.conversationId), (4, e.topicId), (5, e.chatType),
                (6, e.senderId), (7, e.senderName), (8, e.senderType), (9, e.receiverId), (10, e.receiverType),
                (11, e.contentType), (12, e.text), (13, e.atUsers), (14, e.mediaUrl), (15, e.mediaName),
                (16, e.mediaSize), (17, e.duration), (18, e.thumbUrl), (19, e.miniThumbUrl),
                (20, e.faceName), (21, e.faceUrl), (22, e.lat), (23, e.lng), (24, e.locTitle), (25, e.locDesc),
                (26, e.citeMessageId), (27, e.citeContent), (28, e.mergeJson), (29, e.jsonContent),
                (30, e.sequence), (31, e.userSeq), (32, e.sendTime), (33, e.status), (34, e.direction),
                (35, e.mid),
            ]
            for (i, val) in v {
                if let str = val as? String { s.bind(i, str) }
                else if let i64 = val as? Int64 { s.bind(i, i64) }
                else if let i32 = val as? Int { s.bind(i, i32) }
            }
            s.run()
        }
    }

    func messageBySid(_ sid: String) -> MessageEntity? {
        queue.sync {
            let s = Stmt(db, "SELECT \(SQLiteStore.msgCols) FROM messages WHERE sid=? LIMIT 1")
            guard s.ok else { return nil }
            s.bind(1, sid)
            return s.step() ? SQLiteStore.msgFrom(s) : nil
        }
    }

    func messageByContextId(_ convId: String, _ contextId: String) -> MessageEntity? {
        queue.sync {
            let s = Stmt(db, "SELECT \(SQLiteStore.msgCols) FROM messages WHERE conversationId=? AND contextId=? LIMIT 1")
            guard s.ok else { return nil }
            s.bind(1, convId); s.bind(2, contextId)
            return s.step() ? SQLiteStore.msgFrom(s) : nil
        }
    }

    func lastMessageByConv(_ convId: String) -> MessageEntity? {
        queue.sync {
            let s = Stmt(db, "SELECT \(SQLiteStore.msgCols) FROM messages WHERE conversationId=? ORDER BY sendTime DESC LIMIT 1")
            guard s.ok else { return nil }
            s.bind(1, convId)
            return s.step() ? SQLiteStore.msgFrom(s) : nil
        }
    }

    /// 状态按 sid 单调升级（只升不降防旧副本回退；撤回 > 删除 > 已读顺序已由编码保证）
    func setStatusBySid(_ sid: String, _ status: Int) {
        queue.sync {
            let s = Stmt(db, "UPDATE messages SET status=? WHERE sid=? AND status<?")
            guard s.ok else { return }
            s.bind(1, status); s.bind(2, sid); s.bind(3, status)
            s.run()
        }
    }

    // MARK: - 消息查询（M3 聊天页）

    /// 会话消息分页（时间正序返回）：取 mid < beforeMid 的最近 limit 条；beforeMid=0 取最新一页。
    /// 对齐安卓 MessageDao.observeByConv 的 PAGE 窗口语义。
    func messagesByConv(_ convId: String, limit: Int = 20, beforeMid: Int64 = 0) -> [MessageEntity] {
        queue.sync {
            let sql: String
            if beforeMid > 0 {
                sql = "SELECT \(SQLiteStore.msgCols) FROM messages WHERE conversationId=? AND mid<? ORDER BY mid DESC LIMIT ?"
            } else {
                sql = "SELECT \(SQLiteStore.msgCols) FROM messages WHERE conversationId=? ORDER BY mid DESC LIMIT ?"
            }
            let s = Stmt(db, sql)
            guard s.ok else { return [] }
            s.bind(1, convId)
            if beforeMid > 0 { s.bind(2, beforeMid) }
            s.bind(beforeMid > 0 ? 3 : 2, Int64(limit))
            var out: [MessageEntity] = []
            while s.step() { out.append(SQLiteStore.msgFrom(s)) }
            return out.reversed()   // 库里倒序取，反转成时间正序供列表渲染
        }
    }

    /// 服务端 ACK：按 contextId 回填 sid/seq 并置已送达（对齐安卓 ackByContextId）
    func ackByContextId(_ convId: String, _ contextId: String, _ sid: String, _ seq: Int64) {
        queue.sync {
            // 单调升级：新 seq 与**列值**比较（2026-12-19 CI 抓出的真 bug：
            // 旧写法 WHEN ?>? 三个占位符绑同一个 seq → new>seq 恒假 → 永不升级）
            let s = Stmt(db, """
            UPDATE messages SET sid=?,
                sequence=CASE WHEN ?>sequence THEN ? ELSE sequence END,
                userSeq=CASE WHEN ?>userSeq THEN ? ELSE userSeq END,
                status=?
            WHERE conversationId=? AND contextId=? AND status=?
            """)
            guard s.ok else { return }
            s.bind(1, sid); s.bind(2, seq); s.bind(3, seq)
            s.bind(4, seq); s.bind(5, seq); s.bind(6, MsgStatus.SENT)
            s.bind(7, convId); s.bind(8, contextId); s.bind(9, MsgStatus.SENDING)
            s.run()
        }
    }

    /// 按 mid 置状态（不判单调——SEND_FAILED > SENDING 由调用方保证）
    func setStatusByMid(_ mid: Int64, _ status: Int) {
        queue.sync {
            let s = Stmt(db, "UPDATE messages SET status=? WHERE mid=?")
            guard s.ok else { return }
            s.bind(1, status); s.bind(2, mid)
            s.run()
        }
    }

    /// 全部在途消息（ACK watchdog / 启动重发用，对齐安卓 allPending）
    func allPending() -> [MessageEntity] {
        queue.sync {
            let s = Stmt(db, "SELECT \(SQLiteStore.msgCols) FROM messages WHERE status=? AND direction=1")
            guard s.ok else { return [] }
            s.bind(1, MsgStatus.SENDING)
            var out: [MessageEntity] = []
            while s.step() { out.append(SQLiteStore.msgFrom(s)) }
            return out
        }
    }

    func messageByMid(_ mid: Int64) -> MessageEntity? {
        queue.sync {
            let s = Stmt(db, "SELECT \(SQLiteStore.msgCols) FROM messages WHERE mid=? LIMIT 1")
            guard s.ok else { return nil }
            s.bind(1, mid)
            return s.step() ? SQLiteStore.msgFrom(s) : nil
        }
    }

    /// 查指定状态与方向的行（红点回减用：READ 升级前 direction=0 且 status=SENT）
    func messageBySidFull(_ sid: String) -> MessageEntity? { messageBySid(sid) }

    func messageCountByConv(_ convId: String) -> Int64 {
        queue.sync {
            let s = Stmt(db, "SELECT COUNT(*) FROM messages WHERE conversationId=?")
            guard s.ok else { return 0 }
            s.bind(1, convId)
            return s.step() ? s.int(0) : 0
        }
    }

    // MARK: - 会话

    func upsertConversation(_ c: ConversationEntity) {
        queue.sync {
            let s = Stmt(db, """
            INSERT INTO conversations (sessionId, type, peerId, peerName, avatar, lastMsgTime, lastMsgSummary,
                unreadCount, isPinned, isDoNotDisturb, draftMsg, maxSeq, updatedAt)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(sessionId) DO UPDATE SET
                type=excluded.type, peerId=excluded.peerId, peerName=excluded.peerName, avatar=excluded.avatar,
                lastMsgTime=excluded.lastMsgTime, lastMsgSummary=excluded.lastMsgSummary,
                unreadCount=excluded.unreadCount, isPinned=excluded.isPinned,
                isDoNotDisturb=excluded.isDoNotDisturb, draftMsg=excluded.draftMsg,
                maxSeq=excluded.maxSeq, updatedAt=excluded.updatedAt
            """)
            guard s.ok else { return }
            s.bind(1, c.sessionId); s.bind(2, c.type); s.bind(3, c.peerId); s.bind(4, c.peerName)
            s.bind(5, c.avatar); s.bind(6, c.lastMsgTime); s.bind(7, c.lastMsgSummary)
            s.bind(8, c.unreadCount); s.bind(9, c.isPinned); s.bind(10, c.isDoNotDisturb)
            s.bind(11, c.draftMsg); s.bind(12, c.maxSeq); s.bind(13, c.updatedAt)
            s.run()
        }
    }

    fileprivate static func convFrom(_ s: Stmt) -> ConversationEntity {
        var c = ConversationEntity(sessionId: s.str(0))
        c.type = Int(s.int(1)); c.peerId = s.str(2); c.peerName = s.str(3); c.avatar = s.str(4)
        c.lastMsgTime = s.int(5); c.lastMsgSummary = s.str(6); c.unreadCount = Int(s.int(7))
        c.isPinned = s.int(8) != 0; c.isDoNotDisturb = s.int(9) != 0
        c.draftMsg = s.str(10); c.maxSeq = s.int(11); c.updatedAt = s.int(12)
        return c
    }

    private static let convCols = "sessionId, type, peerId, peerName, avatar, lastMsgTime, lastMsgSummary, unreadCount, isPinned, isDoNotDisturb, draftMsg, maxSeq, updatedAt"

    func conversationById(_ id: String) -> ConversationEntity? {
        queue.sync {
            let s = Stmt(db, "SELECT \(SQLiteStore.convCols) FROM conversations WHERE sessionId=?")
            guard s.ok else { return nil }
            s.bind(1, id)
            return s.step() ? SQLiteStore.convFrom(s) : nil
        }
    }

    /// 会话列表：置顶靠前 → updatedAt 降序（安卓 ConversationDao.all 同口径）
    func allConversations() -> [ConversationEntity] {
        queue.sync {
            let s = Stmt(db, "SELECT \(SQLiteStore.convCols) FROM conversations ORDER BY isPinned DESC, updatedAt DESC")
            guard s.ok else { return [] }
            var out: [ConversationEntity] = []
            while s.step() { out.append(SQLiteStore.convFrom(s)) }
            return out
        }
    }

    func advanceMaxSeq(_ convId: String, _ seq: Int64) {
        queue.sync {
            let s = Stmt(db, "UPDATE conversations SET maxSeq=? WHERE sessionId=? AND maxSeq<?")
            guard s.ok else { return }
            s.bind(1, seq); s.bind(2, convId); s.bind(3, seq)
            s.run()
        }
    }

    func setUnreadCount(_ convId: String, _ n: Int) {
        queue.sync {
            let s = Stmt(db, "UPDATE conversations SET unreadCount=? WHERE sessionId=?")
            guard s.ok else { return }
            s.bind(1, n); s.bind(2, convId)
            s.run()
        }
    }

    func touchSummary(_ convId: String, _ summary: String, _ time: Int64) {
        queue.sync {
            let s = Stmt(db, "UPDATE conversations SET lastMsgSummary=?, lastMsgTime=? WHERE sessionId=?")
            guard s.ok else { return }
            s.bind(1, summary); s.bind(2, time); s.bind(3, convId)
            s.run()
        }
    }

    func updateConversationFields(_ c: ConversationEntity) { upsertConversation(c) }

    /// 登出清库（对齐安卓 clearAuth 后数据隔离：换账号不串库）
    func clearAll() {
        queue.sync {
            exec("DELETE FROM messages"); exec("DELETE FROM conversations"); exec("DELETE FROM users")
            exec("DELETE FROM ai_messages"); exec("DELETE FROM ai_sessions")
        }
    }

    // MARK: - 用户

    func upsertUser(_ u: UserEntity) {
        queue.sync {
            let s = Stmt(db, """
            INSERT INTO users (openId, name, avatar, phone, mail, description, remark, status, isFriend)
            VALUES (?,?,?,?,?,?,?,?,?)
            ON CONFLICT(openId) DO UPDATE SET
                name=excluded.name, avatar=excluded.avatar, phone=excluded.phone, mail=excluded.mail,
                description=excluded.description, remark=excluded.remark, status=excluded.status,
                isFriend=excluded.isFriend
            """)
            guard s.ok else { return }
            s.bind(1, u.openId); s.bind(2, u.name); s.bind(3, u.avatar); s.bind(4, u.phone)
            s.bind(5, u.mail); s.bind(6, u.description); s.bind(7, u.remark); s.bind(8, u.status)
            s.bind(9, u.isFriend)
            s.run()
        }
    }

    func userById(_ openId: String) -> UserEntity? {
        queue.sync {
            let s = Stmt(db, "SELECT openId, name, avatar, phone, mail, description, remark, status, isFriend FROM users WHERE openId=?")
            guard s.ok else { return nil }
            s.bind(1, openId)
            guard s.step() else { return nil }
            var u = UserEntity(openId: s.str(0))
            u.name = s.str(1); u.avatar = s.str(2); u.phone = s.str(3); u.mail = s.str(4)
            u.description = s.str(5); u.remark = s.str(6); u.status = Int(s.int(7)); u.isFriend = s.int(8) != 0
            return u
        }
    }

    // MARK: - AI 会话（M6）

    func upsertAiSession(_ e: AiSessionEntity) {
        queue.sync {
            let s = Stmt(db, """
            INSERT INTO ai_sessions (sessionId, title, model, createTime, updateTime)
            VALUES (?,?,?,?,?)
            ON CONFLICT(sessionId) DO UPDATE SET
                title=excluded.title, model=excluded.model,
                createTime=excluded.createTime, updateTime=excluded.updateTime
            """)
            guard s.ok else { return }
            s.bind(1, e.sessionId); s.bind(2, e.title); s.bind(3, e.model)
            s.bind(4, e.createTime); s.bind(5, e.updateTime)
            s.run()
        }
    }

    /// 历史列表（updateTime 降序；空 updateTime 行靠 createTime 排在最后）
    func aiSessions() -> [AiSessionEntity] {
        queue.sync {
            let s = Stmt(db, "SELECT sessionId, title, model, createTime, updateTime FROM ai_sessions ORDER BY CASE WHEN updateTime>0 THEN updateTime ELSE createTime END DESC")
            guard s.ok else { return [] }
            var out: [AiSessionEntity] = []
            while s.step() {
                out.append(AiSessionEntity(sessionId: s.str(0), title: s.str(1), model: s.str(2),
                                           createTime: s.int(3), updateTime: s.int(4)))
            }
            return out
        }
    }

    func aiSession(_ sessionId: String) -> AiSessionEntity? {
        queue.sync {
            let s = Stmt(db, "SELECT sessionId, title, model, createTime, updateTime FROM ai_sessions WHERE sessionId=?")
            guard s.ok else { return nil }
            s.bind(1, sessionId)
            guard s.step() else { return nil }
            return AiSessionEntity(sessionId: s.str(0), title: s.str(1), model: s.str(2),
                                   createTime: s.int(3), updateTime: s.int(4))
        }
    }

    /// 整段覆盖消息（安卓同款：先删后插，顺序即 seq；UI 所见即所存）
    func replaceAiMessages(_ sessionId: String, _ msgs: [(role: String, text: String)], at time: Int64) {
        queue.sync {
            let del = Stmt(db, "DELETE FROM ai_messages WHERE sessionId=?")
            if del.ok { del.bind(1, sessionId); del.run() }
            let ins = Stmt(db, """
            INSERT INTO ai_messages (sessionId, role, text, seq, createTime) VALUES (?,?,?,?,?)
            """)
            guard ins.ok else { return }
            for (i, m) in msgs.enumerated() {
                ins.reset()
                ins.bind(1, sessionId); ins.bind(2, m.role); ins.bind(3, m.text)
                ins.bind(4, Int64(i)); ins.bind(5, time + Int64(i))
                ins.run()
            }
        }
    }

    func aiMessages(_ sessionId: String) -> [(role: String, text: String)] {
        queue.sync {
            let s = Stmt(db, "SELECT role, text FROM ai_messages WHERE sessionId=? ORDER BY seq ASC")
            guard s.ok else { return [] }
            s.bind(1, sessionId)
            var out: [(String, String)] = []
            while s.step() { out.append((s.str(0), s.str(1))) }
            return out
        }
    }

    func aiMessageCount(_ sessionId: String) -> Int {
        queue.sync {
            let s = Stmt(db, "SELECT COUNT(*) FROM ai_messages WHERE sessionId=?")
            guard s.ok else { return 0 }
            s.bind(1, sessionId)
            guard s.step() else { return 0 }
            return Int(s.int(0))
        }
    }

    func deleteAiSession(_ sessionId: String) {
        queue.sync {
            let d1 = Stmt(db, "DELETE FROM ai_messages WHERE sessionId=?")
            if d1.ok { d1.bind(1, sessionId); d1.run() }
            let d2 = Stmt(db, "DELETE FROM ai_sessions WHERE sessionId=?")
            if d2.ok { d2.bind(1, sessionId); d2.run() }
        }
    }
}
