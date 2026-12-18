import SwiftUI
import Combine

/// 会话列表（M2，对齐安卓 MessageTab / PC ConversationManager）：
/// 置顶靠前 + updatedAt 降序（SQLiteStore.allConversations 已按此口径查出）；
/// 头像（文字占位，M3 接 AvatarCache 真图）、名称、摘要、时间、未读（免打扰灰点）。
struct ConversationListView: View {
    @ObservedObject var engine = ChatEngine.shared
    @State private var offlineBanner = false
    @State private var cancellables = Set<AnyCancellable>()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if offlineBanner {
                    Text("网络不可用，当前为离线模式")
                        .font(NexType.caption.font)
                        .frame(maxWidth: .infinity)
                        .padding(6)
                        .background(NexColors.warning.opacity(0.15))
                        .foregroundColor(NexColors.warning)
                }
                if engine.conversations.isEmpty {
                    VStack(spacing: 8) {
                        Text("暂无会话")
                            .font(NexType.body.font)
                            .foregroundColor(NexColors.textHint)
                        Text("发一条消息开始聊天")
                            .font(NexType.caption.font)
                            .foregroundColor(NexColors.textHint)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(NexColors.listBg)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(engine.conversations, id: \.sessionId) { c in
                                row(c)
                            }
                        }
                    }
                    .background(NexColors.listBg)
                }
            }
            .background(NexColors.listBg)
            .navigationTitle("消息")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        AiChatView()
                    } label: {
                        Image(systemName: "sparkles")
                            .foregroundColor(NexColors.brand)
                    }
                    .accessibilityLabel("AI 助手")
                }
            }
            .navigationDestination(for: ConversationEntity.self) { c in
                ChatView(conv: c)
            }
        }
        .onAppear {
            engine.reloadConversations()
            engine.wsConnected
                .receive(on: DispatchQueue.main)
                .sink { connected in offlineBanner = !connected }
                .store(in: &cancellables)
        }
    }

    // MARK: - 行

    private func row(_ c: ConversationEntity) -> some View {
        NavigationLink(value: c) {
            HStack(spacing: 12) {
                avatar(c)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(c.peerName.isEmpty ? c.sessionId : c.peerName)
                            .font(NexType.body.font)
                            .foregroundColor(NexColors.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Text(fmtTime(c.lastMsgTime))
                            .font(NexType.caption.font)
                            .foregroundColor(NexColors.textHint)
                    }
                    HStack {
                        Text(c.lastMsgSummary)
                            .font(NexType.bodyReg.font)
                            .foregroundColor(NexColors.textSecondary)
                            .lineLimit(1)
                        Spacer()
                        if c.unreadCount > 0 {
                            if c.isDoNotDisturb {
                                Text("\(c.unreadCount)")
                                    .font(NexType.micro.font)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(Capsule().fill(NexColors.textHint))
                            } else {
                                Text("\(c.unreadCount)")
                                    .font(NexType.micro.font)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(Capsule().fill(NexColors.unread))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(c.isPinned ? NexColors.card2 : NexColors.card)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 文字头像（首字 + 品牌色底；真图接入在 M3 AvatarCache）
    private func avatar(_ c: ConversationEntity) -> some View {
        let name = c.peerName.isEmpty ? c.sessionId : c.peerName
        let ch = String(name.prefix(1))
        let bg: Color = c.type == ConvType.FORUM ? NexColors.tick
            : (c.type == ConvType.GROUP ? NexColors.accent : NexColors.brand)
        return ZStack {
            Circle().fill(bg.opacity(0.85))
            Text(ch)
                .font(NexType.title.font)
                .foregroundColor(.white)
        }
        .frame(width: 46, height: 46)
    }

    private func fmtTime(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return Self.fmt(date, "HH:mm")
        }
        if cal.isDateInYesterday(date) {
            return "昨天"
        }
        return Self.fmt(date, "MM-dd")
    }

    private static func fmt(_ d: Date, _ p: String) -> String {
        let f = DateFormatter()
        f.dateFormat = p
        return f.string(from: d)
    }
}
