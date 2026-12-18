import Foundation

/// AI 问答会话本地实体（M6，对齐安卓 Room `ai_sessions` 表）。
struct AiSessionEntity {
    var sessionId: String
    var title: String
    var model: String
    var createTime: Int64
    var updateTime: Int64
}

/// NexLinkBot AI 助手（im-mcp SSE，独立于 IM 消息流）。
/// 语义对齐安卓 AiStore.kt（2026-12-13 改造）：会话与消息**本地持久化为主路径**，
/// 服务端 /im-mcp/sessions 仅作权威源做后台同步。冷启动/断网打开即有历史，
/// 服务端不可达不吞记录。
enum AiStore {

    struct AiMsg {
        let role: String          // user / assistant / reasoning
        let text: String
    }

    /// 历史列表项（统一本地/服务端两种来源）
    struct SessionBrief {
        let sessionId: String
        let title: String
        let updateTime: Int64
    }

    private static var store: SQLiteStore { SQLiteStore.shared }

    // MARK: - 模型

    static func llmConfigs() async -> [AiApi.LlmOption] {
        guard let list = try? await AiApi.llmList() else { return [] }
        return list
    }

    // MARK: - 本地：会话列表

    /// 本地历史会话（按最后活跃时间倒序）
    static func localSessions() -> [SessionBrief] {
        store.aiSessions().map {
            SessionBrief(sessionId: $0.sessionId, title: $0.title.isEmpty ? "会话" : $0.title,
                         updateTime: $0.updateTime)
        }
    }

    static func localMessages(_ sessionId: String) -> [AiMsg] {
        store.aiMessages(sessionId).map { AiMsg(role: $0.role, text: $0.text) }
    }

    static func hasLocal(_ sessionId: String) -> Bool {
        store.aiMessageCount(sessionId) > 0
    }

    // MARK: - 服务端同步

    /// 拉服务端会话列表并合并进本地。
    /// 只做「服务端 → 本地」的补充与标题/时间刷新，**不删除**本地条目：
    /// 服务端分页只给最近 50 条、或本次网络抖动返回不全时，误删会直接吞掉用户的聊天记录。
    /// 真正的删除只走 deleteSession（用户主动删）。
    static func syncSessions() async -> [SessionBrief] {
        guard let remote = try? await AiApi.sessions() else { return localSessions() }
        if !remote.isEmpty {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            for s in remote {
                store.upsertAiSession(mergedEntity(remote: s, local: store.aiSession(s.sessionId), now: now))
            }
        }
        return localSessions()
    }

    /// 合并规则（纯函数，可直测；安卓 syncSessions 同语义）：
    /// - 本地标题不空时优先保留（可能是刚发出的首问，服务端标题还没生成）
    /// - 服务端 updateTime<=0 回落 createTime；仍为 0 则保留本地 updateTime，最后兜底 now
    /// - createTime 服务端缺省时保留本地（避免把历史行刷成 0）
    static func mergedEntity(remote: AiApi.SessionBrief, local: AiSessionEntity?, now: Int64) -> AiSessionEntity {
        let title = (local?.title.isEmpty == false) ? local!.title : remote.title
        let createTime: Int64 = {
            if remote.createTime > 0 { return remote.createTime }
            if let c = local?.createTime, c > 0 { return c }
            return now
        }()
        var updateTime = remote.updateTime
        if updateTime <= 0 { updateTime = max(local?.updateTime ?? 0, createTime) }
        return AiSessionEntity(sessionId: remote.sessionId, title: title,
                               model: local?.model ?? "",
                               createTime: createTime, updateTime: updateTime)
    }

    /// 打开一个历史会话：本地有就直接给（离线可用），后台再向服务端对齐一次。
    /// 本地没有则回落服务端（拉到后整段覆盖本地）。
    static func openSession(_ sessionId: String) async -> [AiMsg] {
        let local = localMessages(sessionId)
        if !local.isEmpty {
            _ = try? await pullRemoteMessages(sessionId)   // 后台对齐，不阻塞 UI
            return local
        }
        return await pullRemoteMessages(sessionId)
    }

    /// 拉服务端消息并整段覆盖本地（顺序稳定，避免增量拼接错位）
    private static func pullRemoteMessages(_ sessionId: String) async -> [AiMsg] {
        guard let remote = try? await AiApi.sessionMessages(sessionId), !remote.isEmpty else {
            return []
        }
        let local = remote.map { AiMsg(role: $0.role, text: $0.text) }   // AiApi.AiMsg → AiStore.AiMsg
        replaceLocalMessages(sessionId, local)
        return localMessages(sessionId)
    }

    // MARK: - 本地：写入

    /// 一次问答成功后落库：先写会话行（标题取首个提问），再整段覆盖消息。
    /// 整段覆盖而非追加，保证与 UI 当前看到的顺序/内容完全一致。
    static func saveTurn(_ sessionId: String, title: String, model: String, msgs: [AiMsg]) {
        guard !sessionId.isEmpty else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let old = store.aiSession(sessionId)
        store.upsertAiSession(AiSessionEntity(
            sessionId: sessionId,
            title: old?.title.isEmpty == false ? old!.title : String(title.prefix(60)),
            model: model,
            createTime: old?.createTime ?? now,
            updateTime: now))
        replaceLocalMessages(sessionId, msgs)
    }

    private static func replaceLocalMessages(_ sessionId: String, _ msgs: [AiMsg]) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        // 与安卓 clean 口径一致：正文非空、或 user 行都保留（空 assistant/reasoning 占位丢弃）
        let clean = msgs.filter { !$0.text.isEmpty || $0.role == "user" }
        store.replaceAiMessages(sessionId, clean.map { ($0.role, $0.text) }, at: now)
    }

    /// 删除会话：先删服务端，成功后再删本地（服务端失败时本地不清，避免两端不一致）。
    /// 返回服务端是否删成功（失败时调用方决定提示）。
    @discardableResult
    static func deleteSession(_ sessionId: String) async -> Bool {
        var ok = false
        if (try? await AiApi.deleteSession(sessionId)) != nil { ok = true }
        store.deleteAiSession(sessionId)
        return ok
    }

    /// 只清本地（服务端已无该会话时对齐用）
    static func forgetLocal(_ sessionId: String) {
        store.deleteAiSession(sessionId)
    }
}
