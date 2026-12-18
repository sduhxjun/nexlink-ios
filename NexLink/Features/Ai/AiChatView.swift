import SwiftUI

/// NexLink AI 助手（M6，对齐安卓 AiChatScreen.kt v3 规范）：
/// 标题居中、右上模型切换 + 历史会话入口、思考过程可折叠、
/// 流式 assistant 气泡（upsert 语义：delta 到来时收起尾部思考块，安卓同款）。
/// 本地持久化为主路径：问答结束 saveTurn 落库，历史列表读本地（AiStore）。
/// 线程口径（军规矩）：SQLite 读写与网络在后台线程（Task.detached），
/// @State 修改一律 DispatchQueue.main.async；主线程只做 UI 状态收敛。
struct AiChatView: View {
    /// UI 气泡（比 AiStore.AiMsg 多 streaming 标志；id 稳定防流式重排）
    struct Bubble: Identifiable, Equatable {
        let id: UUID
        var role: String
        var text: String
        var streaming: Bool
    }

    @State private var bubbles: [Bubble] = []
    @State private var sessionId: String?
    @State private var input = ""
    @State private var busy = false
    @State private var errorTip = ""
    @State private var llms: [AiApi.LlmOption] = []
    @State private var showHistory = false
    @State private var historySessions: [AiStore.SessionBrief] = []
    @AppStorage("ai_llm_config_id") private var aiLlmConfigId = ""
    @AppStorage("ai_model") private var aiModel = ""
    @State private var showReasoning = true

    var body: some View {
        VStack(spacing: 0) {
            if bubbles.isEmpty { emptyState } else { msgList }
            if !errorTip.isEmpty { errorBar }
            inputBar
        }
        .background(NexColors.listBg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { topToolbar }
        .sheet(isPresented: $showHistory) { historySheet }
        .task {
            if aiLlmConfigId.isEmpty || aiModel.isEmpty {
                let list = await AiStore.llmConfigs()
                llms = list
                if let first = list.first {
                    aiLlmConfigId = first.id
                    aiModel = first.defaultModel.isEmpty ? (first.models.first ?? "") : first.defaultModel
                }
            }
        }
    }

    // MARK: - 顶栏

    @ToolbarContentBuilder
    private var topToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text("NexLink AI").font(NexType.title.font)
                Text(aiModel.isEmpty ? "智能助手" : aiModel)
                    .font(NexType.micro.font)
                    .foregroundColor(NexColors.textHint)
            }
        }
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Menu {
                if llms.isEmpty {
                    Text("暂无可用模型")
                }
                ForEach(llms, id: \.id) { cfg in
                    ForEach(cfg.models, id: \.self) { m in
                        Button {
                            aiLlmConfigId = cfg.id
                            aiModel = m
                        } label: {
                            HStack {
                                Text("\(cfg.name.isEmpty ? "模型" : cfg.name) / \(m)")
                                if m == aiModel { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "sparkles")
            }
            Button {
                errorTip = ""
                showHistory = true
            } label: {
                Image(systemName: "clock")
            }
        }
    }

    // MARK: - 空态

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(NexColors.brand.opacity(0.85))
                Image(systemName: "sparkles").font(.system(size: 28)).foregroundColor(.white)
            }
            .frame(width: 72, height: 72)
            Text("你好，我是 NexLink AI").font(NexType.title.font)
            Text("试试问我：帮我写一份周报")
                .font(NexType.caption.font)
                .foregroundColor(NexColors.textHint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 消息列表

    private var msgList: some View {
        ScrollView {
            ScrollViewReader { proxy in
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(bubbles) { b in
                        bubble(b).id(b.id)
                    }
                    Color.clear.frame(height: 8).id("ai-bottom")
                }
                .padding(.horizontal, 16)
                .onChange(of: bubbles) { _ in
                    proxy.scrollTo("ai-bottom", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ b: Bubble) -> some View {
        if b.role == "reasoning" {
            // 思考过程：可折叠灰字块（正文 delta 到来即被收起，安卓 dropLastWhile 同款）
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    showReasoning.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "brain")
                            .font(.system(size: 12))
                        Text(b.streaming ? "思考中…" : "思考过程")
                            .font(NexType.caption.font)
                        Image(systemName: showReasoning ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11))
                        Spacer()
                    }
                    .foregroundColor(NexColors.textHint)
                }
                .buttonStyle(.plain)
                if showReasoning && !b.text.isEmpty {
                    Text(b.text)
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.textSecondary)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(NexColors.card2))
                }
            }
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                if b.role == "user" {
                    Spacer(minLength: 48)
                } else {
                    aiAvatarSmall
                }
                Text(b.text.isEmpty && b.streaming ? "…" : b.text)
                    .font(NexType.bodyReg.font)
                    .foregroundColor(b.role == "user" ? .white : NexColors.textPrimary)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 14)
                        .fill(b.role == "user" ? NexColors.brand : NexColors.card))
                if b.role != "user" {
                    Spacer(minLength: 48)
                }
            }
        }
    }

    private var aiAvatarSmall: some View {
        ZStack {
            Circle().fill(NexColors.brand.opacity(0.85))
            Image(systemName: "sparkles").font(.system(size: 13)).foregroundColor(.white)
        }
        .frame(width: 32, height: 32)
    }

    // MARK: - 错误条 / 输入栏

    private var errorBar: some View {
        Text(errorTip)
            .font(NexType.caption.font)
            .foregroundColor(NexColors.warning)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("输入问题…", text: $input, axis: .vertical)
                .font(NexType.bodyReg.font)
                .lineLimit(4)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 18).fill(NexColors.card))
            Button {
                if busy {
                    stop()
                } else {
                    ask()
                }
            } label: {
                Image(systemName: busy ? "stop.fill" : "paperplane.fill")
                    .foregroundColor(busy ? NexColors.warning : .white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(busy ? NexColors.card2 : NexColors.brand))
            }
            .disabled(!busy && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 历史会话

    private var historySheet: some View {
        NavigationStack {
            Group {
                if historySessions.isEmpty {
                    VStack {
                        Text("暂无历史会话")
                            .font(NexType.body.font)
                            .foregroundColor(NexColors.textHint)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    List {
                        ForEach(historySessions, id: \.sessionId) { s in
                            Button {
                                showHistory = false
                                open(sid: s.sessionId)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(s.title.isEmpty ? "会话" : s.title)
                                        .font(NexType.body.font)
                                        .foregroundColor(NexColors.textPrimary)
                                        .lineLimit(1)
                                    Text(fmtTime(s.updateTime))
                                        .font(NexType.micro.font)
                                        .foregroundColor(NexColors.textHint)
                                }
                            }
                        }
                        .onDelete { idx in
                            deleteHistory(at: idx)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("历史会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("新会话") {
                        showHistory = false
                        sessionId = nil
                        bubbles = []
                        errorTip = ""
                    }
                }
            }
        }
        .task {
            // syncSessions 有 SQLite 写，避开主线程
            Task.detached {
                let list = await AiStore.syncSessions()
                DispatchQueue.main.async { historySessions = list }
            }
        }
    }

    // MARK: - 动作

    /// 打开历史会话：本地优先（离线可用），后台再向服务端对齐（AiStore.openSession 语义）
    private func open(sid: String) {
        guard !busy else { return }
        errorTip = ""
        sessionId = sid
        bubbles = []
        Task.detached {
            let msgs = await AiStore.openSession(sid)
            DispatchQueue.main.async {
                bubbles = msgs.map {
                    Bubble(id: UUID(), role: $0.role, text: $0.text, streaming: false)
                }
            }
        }
    }

    private func deleteHistory(at offsets: IndexSet) {
        let targets = offsets.map { historySessions[$0].sessionId }
        historySessions.remove(atOffsets: offsets)
        for sid in targets {
            Task.detached {
                _ = await AiStore.deleteSession(sid)
            }
            if sid == sessionId {
                sessionId = nil
                bubbles = []
            }
        }
    }

    /// 停止：本地立即收尾；服务端 /chat/stop 让 isCancelled 置位（流尽快结束）
    private func stop() {
        guard busy else { return }
        if let sid = sessionId, !sid.isEmpty {
            Task.detached { try? await AiApi.chatStop(sid) }
        }
        if let last = bubbles.last, last.role == "assistant" {
            bubbles[bubbles.count - 1] =
                Bubble(id: last.id, role: "assistant", text: last.text, streaming: false)
        }
        busy = false
        finishTurn()
    }

    private func ask() {
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !busy else { return }
        input = ""
        errorTip = ""
        showReasoning = true
        bubbles += [Bubble(id: UUID(), role: "user", text: question, streaming: false),
                    Bubble(id: UUID(), role: "assistant", text: "", streaming: true)]
        let assistantId = bubbles.last!.id
        busy = true

        var sb = ""      // 正文累积
        var rsb = ""     // 思维链累积
        var latestSid = sessionId ?? ""

        // 主线程调用：尾部 reasoning 行之后 upsert assistant（安卓 dropLastWhile 同款——
        // 正文一来思考块收起；assistant 已存在则原位替换，防流式重排）
        func upsertAssistant(_ text: String, streaming: Bool) {
            var base = bubbles
            while let last = base.last, last.role == "reasoning" { base.removeLast() }
            let row = Bubble(id: assistantId, role: "assistant", text: text, streaming: streaming)
            if let last = base.last, last.role == "assistant" {
                base[base.count - 1] = row
            } else {
                base.append(row)
            }
            bubbles = base
        }

        Task.detached {
            do {
                let finalSid = try await AiApi.chatStream(
                    content: question,
                    sessionId: latestSid,
                    llmConfigId: aiLlmConfigId.isEmpty ? nil : aiLlmConfigId,
                    model: aiModel.isEmpty ? nil : aiModel
                ) { event, data in
                    DispatchQueue.main.async {
                        switch event {
                        case "session":
                            if !data.isEmpty { latestSid = data }
                        case "reasoning":
                            rsb += data
                            if let last = bubbles.last, last.role == "reasoning" {
                                bubbles[bubbles.count - 1].text = rsb
                            } else {
                                bubbles.append(Bubble(id: UUID(), role: "reasoning",
                                                      text: rsb, streaming: true))
                            }
                        case "delta":
                            sb += data
                            upsertAssistant(sb, streaming: true)
                        case "done":
                            upsertAssistant(sb.isEmpty ? "（本次回答为空）" : sb, streaming: false)
                        case "error":
                            errorTip = data.isEmpty ? "服务异常" : data
                            upsertAssistant(sb, streaming: false)
                        default:
                            break
                        }
                    }
                }
                DispatchQueue.main.async {
                    if !finalSid.isEmpty { sessionId = finalSid }
                    busy = false
                    finishTurn()
                }
            } catch {
                let msg = error.localizedDescription
                DispatchQueue.main.async {
                    errorTip = msg
                    // assistant 占位行没收到任何正文就撤掉（安卓同款）
                    if let last = bubbles.last, last.role == "assistant", last.text.isEmpty {
                        bubbles.removeLast()
                    }
                    busy = false
                    finishTurn()
                }
            }
        }
    }

    /// 问答收尾：把 UI 当前所见整段落库（主线程读快照，后台线程写 SQLite）。
    /// 安卓语义：无论成败只要拿到 sessionId 就 saveTurn（标题取首个提问）。
    private func finishTurn() {
        guard let sid = sessionId, !sid.isEmpty else { return }
        let msgs = bubbles
            .filter { !$0.text.isEmpty || $0.role == "user" }
            .map { AiStore.AiMsg(role: $0.role, text: $0.text) }
        let title = bubbles.first(where: { $0.role == "user" })?.text ?? "会话"
        let model = aiModel
        Task.detached {
            AiStore.saveTurn(sid, title: title, model: model, msgs: msgs)
        }
    }

    private func fmtTime(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
}
