import Foundation

/// SSE（text/event-stream）逐行解析器（M6，NexLinkBot /chat/stream）。
/// 协议语义对齐安卓 HttpApi.aiChatStream：
/// - `event:` / `data:` 行，空行即分发一条事件；
/// - `:` 开头是注释行（keep-alive），跳过；
/// - data 多行拼接（安卓 dataBuf.append，无换行——服务端单行 JSON，同口径）。
///
/// 事件名缺省时按 data JSON 的键猜（guessEvent，安卓同款兜底）。
struct SseParser {
    struct Event: Equatable {
        let event: String
        let data: String
    }

    private var pendingEvent = ""
    private var dataBuf = ""

    /// 喂一行（不含行尾换行符）；返回 nil 表示尚未凑齐一条事件。
    mutating func feed(_ line: String) -> Event? {
        // 空行 = 事件边界：有内容才出事件（连续空行不重复出）
        if line.isEmpty {
            if dataBuf.isEmpty && pendingEvent.isEmpty { return nil }
            var ev = pendingEvent
            let data = dataBuf
            if ev.isEmpty || ev == "message" {
                ev = Self.guessEvent(data)
            }
            pendingEvent = ""
            dataBuf = ""
            return Event(event: ev, data: data)
        }
        if line.hasPrefix(":") { return nil }   // keep-alive 注释
        if line.hasPrefix("event:") {
            pendingEvent = String(line.dropFirst("event:".count)).trimmingCharacters(in: .whitespaces)
            return nil
        }
        if line.hasPrefix("data:") {
            // 安卓同口径：removePrefix 后 trim（服务端 JSON 无换行，单段拼接安全）
            dataBuf += String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
            return nil
        }
        return nil
    }

    /// data JSON 键名猜事件（event 行缺失/为 "message" 时兜底，安卓 guessEvent 同款）：
    /// - sessionId+created → session
    /// - text+latencyMs    → done
    /// - message（且键少）→ error
    /// - 其余有 text       → delta
    static func guessEvent(_ data: String) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: Data(data.utf8)),
              let d = o as? [String: Any] else { return "delta" }
        let keys = Set(d.keys)
        if keys.contains("sessionId") && keys.contains("created") { return "session" }
        if keys.contains("text") && keys.contains("latencyMs") { return "done" }
        if keys.contains("message") && keys.count <= 2 { return "error" }
        return keys.contains("text") ? "delta" : "delta"
    }

    /// data 归一化（安卓 normalizeSseData 同款）：服务端每条 data 都是 JSON，
    /// 上层只关心纯文本，避免把协议 JSON 拼进气泡。
    /// - session   → sessionId
    /// - error     → message
    /// - reasoning / delta / done → text（done 正文已由 delta 累积，通常空）
    static func normalize(_ event: String, data: String, sessionId: String) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: Data(data.utf8)),
              let d = o as? [String: Any] else { return data }
        switch event {
        case "session": return sessionId
        case "error":
            if let m = d["message"] as? String { return m }
            return data
        case "reasoning", "delta", "done":
            if let t = d["text"] as? String { return t }
            return ""
        default: return data
        }
    }

    /// 从 data JSON 里取 sessionId 字段（session 事件专用，安卓取 "sessionId"）
    static func sessionId(from data: String) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: Data(data.utf8)),
              let d = o as? [String: Any] else { return "" }
        return d["sessionId"] as? String ?? ""
    }
}
