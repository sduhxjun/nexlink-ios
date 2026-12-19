import SwiftUI

/// M8 通讯录（对齐安卓 ContactsScreen / FriendRequestsScreen / 搜索添加）：
/// 新的朋友（申请红点）→ 搜索添加 → 发起群聊 → 好友列表。
struct ContactsView: View {
    @State private var friends: [MsgApi.FriendItem] = []
    @State private var requests: [SocialApi.EventMsg] = []
    @State private var loading = false
    @State private var err: String?

    @State private var showRequests = false
    @State private var showSearch = false
    @State private var showGroupCreate = false
    @State private var selectedFriend: MsgApi.FriendItem?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavRow(icon: "person.badge.plus", title: "新的朋友", tint: .orange) {
                        showRequests = true
                    } trailing: {
                        if !requests.isEmpty {
                            Text("\(requests.count)")
                                .font(NexType.caption.font).foregroundColor(.white)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Capsule().fill(Color.red))
                        }
                    }
                    NavRow(icon: "magnifyingglass", title: "搜索添加", tint: .blue) {
                        showSearch = true
                    } trailing: { EmptyView() }
                    NavRow(icon: "person.3", title: "发起群聊", tint: .green) {
                        showGroupCreate = true
                    } trailing: { EmptyView() }
                }
                Section("好友 (\(friends.count))") {
                    if friends.isEmpty && !loading {
                        Text("暂无好友，可通过搜索添加")
                            .font(NexType.caption.font)
                            .foregroundColor(NexColors.textHint)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    }
                    ForEach(friends, id: \.openId) { f in
                        Button { selectedFriend = f } label: {
                            HStack(spacing: 12) {
                                AvatarBadge(name: f.name, url: f.avatar, size: 42)
                                Text(f.name.isEmpty ? f.openId : f.name)
                                    .font(NexType.body.font)
                                    .foregroundColor(NexColors.textPrimary)
                                Spacer()
                            }
                        }
                    }
                }
                if let err {
                    Text(err)
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.warning)
                        .padding()
                }
            }
            .listStyle(.insetGrouped)
            .background(NexColors.listBg)
            .navigationTitle("通讯录")
            .overlay {
                if loading && friends.isEmpty {
                    ProgressView()
                }
            }
            .refreshable { await reload() }
            .task { await reload() }
            .sheet(isPresented: $showRequests) {
                FriendRequestsView(requests: $requests, onChanged: { Task { await reload() } })
            }
            .sheet(isPresented: $showSearch) {
                UserSearchView()
            }
            .sheet(isPresented: $showGroupCreate) {
                GroupCreateView()
            }
            .sheet(item: $selectedFriend) { f in
                FriendDetailView(friend: f, onChanged: { Task { await reload() } })
            }
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        err = nil
        do {
            let fs = try await MsgApi.friendList()
            let events = try await SocialApi.eventSync()
            await MainActor.run {
                friends = fs
                requests = SocialApi.pendingFriendRequests(events)
            }
        } catch {
            await MainActor.run { err = "加载失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 好友详情（发消息 / 备注 / 删除）

struct FriendDetailView: View {
    let friend: MsgApi.FriendItem
    let onChanged: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var remark = ""
    @State private var busy = false
    @State private var msg: String?
    @State private var goChat: ConversationEntity?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        AvatarBadge(name: friend.name, url: friend.avatar, size: 56)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(friend.name.isEmpty ? friend.openId : friend.name)
                                .font(NexType.title.font)
                                .foregroundColor(NexColors.textPrimary)
                            Text(friend.openId)
                                .font(NexType.caption.font)
                                .foregroundColor(NexColors.textHint)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    HStack {
                        Text("备注")
                            .foregroundColor(NexColors.textSecondary)
                        TextField("填写备注", text: $remark)
                            .multilineTextAlignment(.trailing)
                    }
                    Button("保存备注") { Task { await saveRemark() } }
                        .disabled(busy || remark.isEmpty)
                }
                Section {
                    Button {
                        let c = ChatEngine.shared.ensureP2pConv(
                            peerId: friend.openId, peerName: friend.name)
                        goChat = c
                    } label: {
                        Label("发消息", systemImage: "message")
                    }
                    Button(role: .destructive) {
                        Task { await removeFriend() }
                    } label: {
                        Label("删除好友", systemImage: "person.badge.minus")
                    }
                    .disabled(busy)
                }
                if let msg {
                    Text(msg).font(NexType.caption.font).foregroundColor(NexColors.warning)
                }
            }
            .navigationTitle("好友资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: Binding(
                get: { goChat != nil },
                set: { if !$0 { goChat = nil } })) {
                if let c = goChat {
                    NavigationStack { ChatView(conv: c) }
                }
            }
            .onAppear { remark = friend.name }
        }
    }

    private func saveRemark() async {
        busy = true; msg = nil
        defer { busy = false }
        do {
            try await SocialApi.friendRemark(friend.openId, remark)
            await MainActor.run { msg = "备注已保存" ; onChanged() }
        } catch {
            await MainActor.run { msg = "保存失败：\(error.localizedDescription)" }
        }
    }

    private func removeFriend() async {
        busy = true; msg = nil
        defer { busy = false }
        do {
            try await SocialApi.friendRemove(friend.openId)
            onChanged()
            dismiss()
        } catch {
            await MainActor.run { msg = "删除失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 新的朋友（申请列表，安卓 FriendRequestsScreen 同款）

struct FriendRequestsView: View {
    @Binding var requests: [SocialApi.EventMsg]
    let onChanged: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busyMid: String?
    @State private var err: String?

    var body: some View {
        NavigationStack {
            List {
                if requests.isEmpty {
                    Text("暂无好友申请")
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.textHint)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 40)
                }
                ForEach(requests, id: \.mid) { ev in
                    HStack(spacing: 12) {
                        AvatarBadge(name: ev.senderId, url: "", size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ev.senderId)
                                .font(NexType.body.font)
                                .foregroundColor(NexColors.textPrimary)
                            let reason = SocialApi.requestReason(ev.jsonContent)
                            if !reason.isEmpty {
                                Text(reason)
                                    .font(NexType.caption.font)
                                    .foregroundColor(NexColors.textHint)
                            }
                        }
                        Spacer()
                        if busyMid == ev.mid {
                            ProgressView()
                        } else {
                            Button("拒绝") { Task { await handle(ev, agree: false) } }
                                .font(NexType.caption.font)
                            Button("同意") { Task { await handle(ev, agree: true) } }
                                .font(NexType.caption.font)
                        }
                    }
                }
                if let err {
                    Text(err).font(NexType.caption.font).foregroundColor(NexColors.warning)
                }
            }
            .navigationTitle("新的朋友")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func handle(_ ev: SocialApi.EventMsg, agree: Bool) async {
        busyMid = ev.mid; err = nil
        defer { busyMid = nil }
        do {
            if agree { try await SocialApi.eventAgree(ev.mid) }
            else { try await SocialApi.eventRefuse(ev.mid) }
            await MainActor.run {
                requests.removeAll { $0.mid == ev.mid }
                onChanged()
            }
        } catch {
            await MainActor.run { err = "操作失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 搜索添加（手机号 / 邮箱，安卓 Directory.ensureUser 同源接口）

struct UserSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""
    @State private var found: MsgApi.PeerInfo?
    @State private var searching = false
    @State private var busy = false
    @State private var msg: String?
    @State private var done = false

    var body: some View {
        NavigationStack {
            Form {
                Section("手机号或邮箱") {
                    TextField("输入手机号 / 邮箱", text: $keyword)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                    Button("搜索") { Task { await search() } }
                        .disabled(keyword.isEmpty || searching)
                }
                if let found {
                    Section("结果") {
                        HStack(spacing: 12) {
                            AvatarBadge(name: found.name, url: found.avatar, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(found.name.isEmpty ? found.openId : found.name)
                                    .font(NexType.body.font)
                                    .foregroundColor(NexColors.textPrimary)
                                Text(found.openId)
                                    .font(NexType.caption.font)
                                    .foregroundColor(NexColors.textHint)
                            }
                            Spacer()
                            Button(busy ? "..." : "加好友") {
                                Task { await add(found) }
                            }
                            .disabled(busy)
                        }
                    }
                }
                if let msg {
                    Section { Text(msg).font(NexType.caption.font).foregroundColor(NexColors.warning) }
                }
            }
            .navigationTitle("搜索添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func search() async {
        searching = true; found = nil; msg = nil
        defer { searching = false }
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let p: MsgApi.PeerInfo?
            if kw.contains("@") { p = try await SocialApi.userByMail(kw) }
            else { p = try await SocialApi.userByPhone(kw) }
            await MainActor.run {
                found = p
                if p == nil { msg = "未找到用户" }
            }
        } catch {
            await MainActor.run { msg = "搜索失败：\(error.localizedDescription)" }
        }
    }

    private func add(_ p: MsgApi.PeerInfo) async {
        busy = true; msg = nil
        defer { busy = false }
        do {
            try await SocialApi.friendAdd(friendId: p.openId, remark: "", source: "SEARCH")
            await MainActor.run { msg = "申请已发送"; done = true }
        } catch {
            await MainActor.run { msg = "发送失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 通用小组件

struct NavRow<Trailing: View>: View {
    let icon: String
    let title: String
    var tint: Color
    let action: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(tint))
                Text(title)
                    .font(NexType.body.font)
                    .foregroundColor(NexColors.textPrimary)
                Spacer()
                trailing()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12))
                    .foregroundColor(NexColors.textHint)
            }
        }
    }
}

struct AvatarBadge: View {
    let name: String
    let url: String
    var size: CGFloat
    @State private var img: UIImage?

    var body: some View {
        Group {
            if let img {
                Image(uiImage: img)
                    .resizable().scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(NexColors.card2)
                    .frame(width: size, height: size)
                    .overlay(Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundColor(NexColors.textSecondary))
            }
        }
        .task(id: url) {
            guard !url.isEmpty else { return }
            img = await MediaKit.remoteImage(url)
        }
    }
}

extension MsgApi.FriendItem: Identifiable {
    var id: String { openId }
}
