import SwiftUI
import Combine

/// 聊天页（M3，对齐安卓 ui/chat/ChatScreen.kt 核心行为）：
/// 时间分隔（>5min 显示）、连续消息 compact（同 sender 且不显示时间）、
/// 气泡 12 类型、SEND_FAILED 点击重发、自动滚底用「最新 mid 变化」触发键
/// （2026-12-17 记忆坑：满页后条数不变，size 判据永不触发）。
struct ChatView: View {
    let conv: ConversationEntity
    @ObservedObject private var engine = ChatEngine.shared
    @State private var messages: [MessageEntity] = []
    @State private var draft: String = ""
    @State private var loadingOlder = false
    @State private var cancellables = Set<AnyCancellable>()
    @State private var lastTopMid: Int64 = 0

    private let pageSize = 20

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if messages.count >= pageSize {
                            Button("加载更早消息") {
                                loadOlder()
                            }
                            .font(NexType.caption.font)
                            .foregroundColor(NexColors.textHint)
                            .padding(.vertical, 8)
                        }
                        ForEach(Array(messages.enumerated()), id: \.element.mid) { idx, m in
                            row(idx, m)
                                .id(m.mid)
                        }
                        Color.clear.frame(height: 1).id("chat-bottom")
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                .background(NexColors.listBg)
                .onChange(of: bottomKey) { _ in
                    // 自动滚底：最新消息 mid 变化才触发；用户上翻历史（lastTopMid 已前移）不抢滚动
                    guard let last = messages.last else { return }
                    let isMine = last.direction == 1
                    let atBottom = lastTopMid == 0 || isMine
                    if atBottom {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("chat-bottom", anchor: .bottom)
                        }
                    }
                }
                .onAppear {
                    withAnimation(nil) { proxy.scrollTo("chat-bottom", anchor: .bottom) }
                }
            }
            inputBar
        }
        .navigationTitle(conv.peerName.isEmpty ? conv.sessionId : conv.peerName)
        .navigationBarTitleDisplayMode(.inline)
        .background(NexColors.card)
        .onAppear(perform: setup)
        .onDisappear(perform: teardown)
    }

    // MARK: - 数据流

    private func setup() {
        engine.activeConv = conv.sessionId
        engine.markRead(conv.sessionId)
        reload()
        engine.uiEvents
            .receive(on: DispatchQueue.main)
            .sink { [weak self] convId in
                guard let self, convId == self.conv.sessionId else { return }
                self.reload()
            }
            .store(in: &cancellables)
    }

    private func teardown() {
        if engine.activeConv == conv.sessionId { engine.activeConv = "" }
        cancellables.removeAll()
    }

    private func reload() {
        let fresh = engine.store.messagesByConv(conv.sessionId, limit: pageSize)
        // 保留已加载的更早历史（上翻分页后新消息进来不丢页）
        let hasOlder = lastTopMid != 0 && messages.count > fresh.count
        if !hasOlder {
            messages = fresh
        } else {
            let old = messages.filter { $0.mid < fresh.first?.mid ?? .max }
            messages = old + fresh
        }
    }

    private var bottomKey: Int64 { messages.last?.mid ?? 0 }

    private func loadOlder() {
        guard !loadingOlder, let top = messages.first else { return }
        loadingOlder = true
        let older = engine.store.messagesByConv(conv.sessionId, limit: pageSize, beforeMid: top.mid)
        if !older.isEmpty { lastTopMid = older.first?.mid ?? top.mid }
        messages = older + messages
        loadingOlder = false
    }

    // MARK: - 行渲染

    private func showTime(_ idx: Int) -> Bool {
        guard idx > 0 else { return true }
        return messages[idx].sendTime - messages[idx - 1].sendTime > 5 * 60_000
    }

    private func compact(_ idx: Int) -> Bool {
        idx > 0 && messages[idx - 1].senderId == messages[idx].senderId && !showTime(idx)
    }

    @ViewBuilder
    private func row(_ idx: Int, _ m: MessageEntity) -> some View {
        let mine = m.direction == 1
        VStack(spacing: 2) {
            if showTime(idx) {
                Text(bubbleTime(m.sendTime))
                    .font(NexType.micro.font)
                    .foregroundColor(NexColors.textHint)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            HStack(alignment: .top, spacing: 8) {
                if mine { Spacer(minLength: 64) }
                bubble(m, mine: mine)
                if !mine { Spacer(minLength: 64) }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ m: MessageEntity, mine: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            if mine { statusView(m) }
            body(m, mine: mine)
            if !mine { statusView(m) }
        }
    }

    @ViewBuilder
    private func statusView(_ m: MessageEntity) -> some View {
        if m.status == MsgStatus.SENDING {
            Text("···")
                .font(NexType.caption.font)
                .foregroundColor(NexColors.textHint)
        } else if m.status == MsgStatus.SEND_FAILED {
            Button {
                engine.resend(m)
            } label: {
                Text("!")
                    .font(NexType.body.font.bold())
                    .foregroundColor(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(NexColors.danger))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func body(_ m: MessageEntity, mine: Bool) -> some View {
        switch m.contentType {
        case Messages.T_TEXT, Messages.T_JSON:
            TextBubble(text: m.text, mine: mine)
        case Messages.T_FILE:
            FileBubble(m: m, mine: mine)
        case Messages.T_FACE:
            FaceBubble(m: m)
        case Messages.T_GEO:
            GeoBubble(m: m, mine: mine)
        case Messages.T_MERGE:
            TextBubble(text: m.text.isEmpty ? "[聊天记录]" : m.text, mine: mine)
        case Messages.T_VOIP:
            VoipBubble(m: m)
        case Messages.T_SYSTEM:
            SystemBubble(text: MsgCodec.systemSummary(m.jsonContent))
        case Messages.T_IMAGE, Messages.T_VOICE, Messages.T_VIDEO:
            MediaPlaceholder(m: m, mine: mine)
        default:
            if !m.text.isEmpty {
                TextBubble(text: m.text, mine: mine)
            } else {
                SystemBubble(text: "[暂不支持的消息类型]")
            }
        }
    }

    // MARK: - 输入栏

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("发消息…", text: $draft, axis: .vertical)
                .font(NexType.bodyReg.font)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 18).fill(NexColors.card2))
            Button {
                sendDraft()
            } label: {
                Text("发送")
                    .font(NexType.body.font)
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 16)
                        .fill(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              ? NexColors.textHint : NexColors.brand))
            }
            .buttonStyle(.plain)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(NexColors.card)
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""          // 发送后显式清空（12-17 记忆坑：不清草稿重进会话回填）
        // 军规矩：落库/发送全走后台（UI 只改 draft 并触发）
        Task { engine.sendText(conv, text) }
    }

    // MARK: - 时间格式（对齐安卓 TimeFmt.bubbleTime）

    private func bubbleTime(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let cal = Calendar.current
        if cal.isDateInToday(date) { return Self.fmt(date, "HH:mm") }
        if cal.isDateInYesterday(date) { return "昨天 " + Self.fmt(date, "HH:mm") }
        return Self.fmt(date, "MM-dd HH:mm")
    }

    private static func fmt(_ d: Date, _ p: String) -> String {
        let f = DateFormatter()
        f.dateFormat = p
        return f.string(from: d)
    }
}

// MARK: - 气泡组件

/// 文本气泡（bare 模式对齐 PC 11-27 拍板：mine 品牌浅底 / theirs 白底，无描边）
struct TextBubble: View {
    let text: String
    let mine: Bool

    var body: some View {
        Text(text)
            .font(NexType.bodyReg.font)
            .foregroundColor(mine ? NexColors.bubbleMineText : NexColors.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(mine ? NexColors.bubbleMine : NexColors.bubblePeer))
            .frame(maxWidth: 320, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 文件气泡（对齐安卓 2026-12-17 微信样式：白色卡片 + 扩展名色块徽标）
struct FileBubble: View {
    let m: MessageEntity
    let mine: Bool

    private var badge: (String, Color) {
        let ext = (m.mediaName as NSString).pathExtension.uppercased()
        switch ext {
        case "DOC", "DOCX": return ("W", NexColors.fileW)
        case "XLS", "XLSX": return ("X", NexColors.fileX)
        case "PPT", "PPTX": return ("P", NexColors.fileP)
        case "PDF": return ("PDF", NexColors.filePdf)
        case "CSV": return ("CSV", NexColors.fileCsv)
        default: return (ext.isEmpty ? "FILE" : String(ext.prefix(4)), NexColors.fileTxt)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(m.mediaName.isEmpty ? "未命名文件" : m.mediaName)
                    .font(NexType.bodyReg.font)
                    .foregroundColor(NexColors.textPrimary)
                    .lineLimit(2)
                Text(m.mediaSize.isEmpty ? "" : m.mediaSize + " B")
                    .font(NexType.micro.font)
                    .foregroundColor(NexColors.textHint)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(badge.1)
                Text(badge.0)
                    .font(NexType.body.font.bold())
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)
        }
        .padding(10)
        .frame(maxWidth: 260, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(NexColors.card))
    }
}

struct FaceBubble: View {
    let m: MessageEntity
    var body: some View {
        Text(m.faceName.isEmpty ? m.text : m.faceName)
            .font(.system(size: 40))
            .padding(.vertical, 4)
    }
}

struct GeoBubble: View {
    let m: MessageEntity
    let mine: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text("📍")
            VStack(alignment: .leading, spacing: 2) {
                Text(m.locTitle.isEmpty ? "位置" : m.locTitle)
                    .font(NexType.bodyReg.font)
                    .foregroundColor(NexColors.textPrimary)
                if !m.locDesc.isEmpty {
                    Text(m.locDesc)
                        .font(NexType.micro.font)
                        .foregroundColor(NexColors.textHint)
                        .lineLimit(1)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(mine ? NexColors.bubbleMine : NexColors.bubblePeer))
    }
}

struct VoipBubble: View {
    let m: MessageEntity
    var body: some View {
        HStack(spacing: 8) {
            Text(m.jsonContent.contains("\"video\"") ? "📹" : "📞")
            Text(MsgCodec.voipSummaryFromJson(m.jsonContent))
                .font(NexType.bodyReg.font)
                .foregroundColor(NexColors.textPrimary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(NexColors.card))
    }
}

struct SystemBubble: View {
    let text: String
    var body: some View {
        Text(text)
            .font(NexType.micro.font)
            .foregroundColor(NexColors.textHint)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
    }
}

/// 富媒体占位（M3 先渲染摘要文案；M4 接上传/下载后换真图）
struct MediaPlaceholder: View {
    let m: MessageEntity
    let mine: Bool
    var body: some View {
        let label: String
        switch m.contentType {
        case Messages.T_IMAGE: label = "[图片]"
        case Messages.T_VOICE: label = "[语音] " + MsgCodec.fmtDuration(m.duration)
        default: label = "[视频]"
        }
        return Text(label)
            .font(NexType.bodyReg.font)
            .foregroundColor(mine ? NexColors.bubbleMineText : NexColors.textSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(mine ? NexColors.bubbleMine : NexColors.bubblePeer))
    }
}
