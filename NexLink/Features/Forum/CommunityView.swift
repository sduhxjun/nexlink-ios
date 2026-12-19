import SwiftUI

/// M8 社区：我的社区（userForumMaps 唯一入口）→ 频道列表（已加入/全部）→ 加入/退出。
/// 频道会话本体出现在消息列表（读扩散），此处提供发现与管理入口（对齐安卓 CommunityScreen）。
struct CommunityView: View {
    @State private var forums: [(SocialApi.ForumInfo, [SocialApi.ForumChannel])] = []
    @State private var loading = false
    @State private var err: String?
    @State private var busyTopic: String?

    var body: some View {
        NavigationStack {
            List {
                if forums.isEmpty && !loading && err == nil {
                    Text("尚未加入任何社区")
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.textHint)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 40)
                }
                ForEach(forums, id: \.0.forumId) { pair in
                    Section(header:
                        HStack(spacing: 10) {
                            AvatarBadge(name: pair.0.name, url: pair.0.avatar, size: 26)
                            Text(pair.0.name.isEmpty ? "社区 \(pair.0.forumId.suffix(6))" : pair.0.name)
                                .font(NexType.body.font)
                        }) {
                        channelRows(pair.1)
                    }
                }
                if let err {
                    Text(err).font(NexType.caption.font).foregroundColor(NexColors.warning)
                }
            }
            .listStyle(.insetGrouped)
            .background(NexColors.listBg)
            .navigationTitle("社区")
            .overlay { if loading && forums.isEmpty { ProgressView() } }
            .refreshable { await reload() }
            .task { await reload() }
        }
    }

    @ViewBuilder
    private func channelRows(_ channels: [SocialApi.ForumChannel]) -> some View {
        ForEach(channels, id: \.topicId) { c in
            HStack(spacing: 12) {
                Image(systemName: "number")
                    .foregroundColor(NexColors.textHint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.name.isEmpty ? c.topicId : c.name)
                        .font(NexType.body.font)
                        .foregroundColor(NexColors.textPrimary)
                    if c.memberCount > 0 {
                        Text("\(c.memberCount) 人")
                            .font(NexType.caption.font)
                            .foregroundColor(NexColors.textHint)
                    }
                }
                Spacer()
                if busyTopic == c.topicId {
                    ProgressView()
                } else if c.joined {
                    channelLink(c)
                    Button("退出") { Task { await toggle(c, join: false) } }
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.warning)
                } else {
                    Button("加入") { Task { await toggle(c, join: true) } }
                        .font(NexType.caption.font)
                }
            }
        }
    }

    /// 已加入频道 → 打开对应会话（会话行由消息列表的社区读扩散建立）
    @ViewBuilder
    private func channelLink(_ c: SocialApi.ForumChannel) -> some View {
        if !c.sessionId.isEmpty, let conv = ChatEngine.shared.conversations.first(where: {
            $0.sessionId == c.sessionId
        }) {
            NavigationLink(destination: ChatView(conv: conv)) {
                Text("进入").font(NexType.caption.font)
            }
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        err = nil
        do {
            let me = ChatEngine.shared.ownerId
            let maps = try await MsgApi.userForumMaps(userId: me)
            var out: [(SocialApi.ForumInfo, [SocialApi.ForumChannel])] = []
            for m in maps {
                guard let fid = m.forumId, !fid.isEmpty else { continue }
                let info = (try? await SocialApi.forumById(fid)) ??
                    SocialApi.ForumInfo(forumId: fid, name: "", avatar: "")
                // 已加入频道为主视图；全部频道作为发现补充（去重）
                var mine = (try? await SocialApi.forumMyTopics(fid)) ?? []
                if mine.isEmpty { mine = (try? await SocialApi.forumTopics(fid)) ?? [] }
                out.append((info, mine))
            }
            await MainActor.run { forums = out }
        } catch {
            await MainActor.run { err = "加载失败：\(error.localizedDescription)" }
        }
    }

    private func toggle(_ c: SocialApi.ForumChannel, join: Bool) async {
        busyTopic = c.topicId
        defer { busyTopic = nil }
        do {
            if join { try await SocialApi.forumJoin(c.topicId) }
            else { try await SocialApi.forumQuit(c.topicId) }
            await reload()
        } catch {
            await MainActor.run { err = "操作失败：\(error.localizedDescription)" }
        }
    }
}
