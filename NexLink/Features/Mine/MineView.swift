import SwiftUI

/// M8 我的：资料卡 / 资料编辑 / 改密码 / 收藏 / 退出登录（对齐安卓 MineScreen 摘要版）。
struct MineView: View {
    @EnvironmentObject private var session: Session
    @State private var name = ""
    @State private var description_ = ""
    @State private var avatar = ""
    @State private var openId = ""
    @State private var loading = false
    @State private var showEdit = false
    @State private var showPwd = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        AvatarBadge(name: name, url: avatar, size: 58)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name.isEmpty ? "…" : name)
                                .font(NexType.title.font)
                                .foregroundColor(NexColors.textPrimary)
                            Text(openId)
                                .font(NexType.caption.font)
                                .foregroundColor(NexColors.textHint)
                            if !description_.isEmpty {
                                Text(description_)
                                    .font(NexType.caption.font)
                                    .foregroundColor(NexColors.textSecondary)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    Button { showEdit = true } label: {
                        Label("编辑资料", systemImage: "pencil")
                    }
                }
                Section {
                    NavigationLink(destination: FavoriteView()) {
                        Label("我的收藏", systemImage: "star")
                    }
                    Button { showPwd = true } label: {
                        Label("修改密码", systemImage: "lock")
                    }
                }
                Section {
                    Button(role: .destructive) {
                        session.signOut()
                    } label: {
                        Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("我的")
            .overlay { if loading { ProgressView() } }
            .task { await load() }
            .sheet(isPresented: $showEdit) {
                ProfileEditView(name: name, description: description_, avatar: avatar)
            }
            .sheet(isPresented: $showPwd) {
                ChangePasswordView()
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        openId = ChatEngine.shared.ownerId
        // /open-user/current 是本人权威源（topList/免打扰同源，M2 已接入）
        do {
            let j = try await MsgApi.bodyRow(
                try await HttpClient.shared.getBody("/open-user/current"))
            await MainActor.run {
                name = j.str("name", "userName", "nickName") ?? ""
                description_ = j.str("description") ?? ""
                avatar = j.str("avatar") ?? ""
            }
        } catch { /* 资料加载失败不阻塞页面 */ }
    }
}

// MARK: - 资料编辑（POST /open-user/update 全量三字段）

struct ProfileEditView: View {
    let name: String
    let description: String
    let avatar: String
    @Environment(\.dismiss) private var dismiss
    @State private var nameText = ""
    @State private var descText = ""
    @State private var busy = false
    @State private var err: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("昵称") { TextField("昵称", text: $nameText) }
                Section("个性签名") { TextField("签名", text: $descText) }
                if let err {
                    Text(err).font(NexType.caption.font).foregroundColor(NexColors.warning)
                }
            }
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(nameText.isEmpty || busy)
                }
            }
            .onAppear {
                nameText = name
                descText = description
            }
        }
    }

    private func save() async {
        busy = true; err = nil
        defer { busy = false }
        do {
            // 契约：全量回填 avatar（安卓 updateUser 同款）
            try await SocialApi.updateUser(name: nameText, description: descText, avatar: avatar)
            dismiss()
        } catch {
            await MainActor.run { err = "保存失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 修改密码（POST /open-user/change-password）

struct ChangePasswordView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var oldPass = ""
    @State private var newPass = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var err: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("原密码") {
                    SecureField("原密码", text: $oldPass)
                }
                Section("新密码") {
                    SecureField("新密码", text: $newPass)
                    SecureField("确认新密码", text: $confirm)
                }
                if let err {
                    Text(err).font(NexType.caption.font).foregroundColor(NexColors.warning)
                }
            }
            .navigationTitle("修改密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(oldPass.isEmpty || newPass.count < 6 || newPass != confirm || busy)
                }
            }
        }
    }

    private func save() async {
        busy = true; err = nil
        defer { busy = false }
        do {
            try await SocialApi.changePassword(oldPass: oldPass, newPass: newPass)
            dismiss()
        } catch {
            await MainActor.run { err = "修改失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 收藏列表（POST /favorite/list → body.list；滑动删除）

struct FavoriteView: View {
    @State private var items: [SocialApi.FavoriteItem] = []
    @State private var loading = false
    @State private var err: String?

    var body: some View {
        List {
            if items.isEmpty && !loading && err == nil {
                Text("暂无收藏；长按聊天消息即可收藏")
                    .font(NexType.caption.font)
                    .foregroundColor(NexColors.textHint)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 40)
            }
            ForEach(items, id: \.mid) { f in
                VStack(alignment: .leading, spacing: 4) {
                    Text(f.senderName.isEmpty ? f.senderId : f.senderName)
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.textHint)
                    Text(f.summary())
                        .font(NexType.body.font)
                        .foregroundColor(NexColors.textPrimary)
                        .lineLimit(3)
                }
                .padding(.vertical, 2)
            }
            .onDelete { idx in
                Task {
                    for i in idx {
                        let mid = items[i].mid
                        try? await SocialApi.favoriteRemove(mid)
                    }
                    await reload()
                }
            }
            if let err {
                Text(err).font(NexType.caption.font).foregroundColor(NexColors.warning)
            }
        }
        .navigationTitle("我的收藏")
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        err = nil
        do {
            let list = try await SocialApi.favoriteList()
            await MainActor.run { items = list }
        } catch {
            await MainActor.run { err = "加载失败：\(error.localizedDescription)" }
        }
    }
}
