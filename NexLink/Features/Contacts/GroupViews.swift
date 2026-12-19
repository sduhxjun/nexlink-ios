import SwiftUI
import CoreImage

/// M8 群组：建群（好友多选）+ 群信息/管理（对齐安卓 GroupInfoScreen 摘要版）。
/// 管理项按契约全量接线：改名/公告/邀请/踢人/设管理员/转让/退群/解散。
/// M9 追加：群二维码（GroupQrView）/ 全员禁言（/group/mute）/ 成员群昵称（/group/member-nickname）。
struct GroupCreateView: View {
    var onCreated: ((SocialApi.GroupInfo) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var friends: [MsgApi.FriendItem] = []
    @State private var selected = Set<String>()
    @State private var name = ""
    @State private var loading = false
    @State private var busy = false
    @State private var err: String?

    var body: some View {
        NavigationStack {
            List {
                Section("群名称") {
                    TextField("输入群名称", text: $name)
                }
                Section("选择成员 (\(selected.count))") {
                    if loading {
                        ProgressView().padding()
                    }
                    ForEach(friends, id: \.openId) { f in
                        Button {
                            if selected.contains(f.openId) { selected.remove(f.openId) }
                            else { selected.insert(f.openId) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected.contains(f.openId)
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selected.contains(f.openId) ? .blue : NexColors.textHint)
                                AvatarBadge(name: f.name, url: f.avatar, size: 36)
                                Text(f.name.isEmpty ? f.openId : f.name)
                                    .font(NexType.body.font)
                                    .foregroundColor(NexColors.textPrimary)
                                Spacer()
                            }
                        }
                    }
                }
                if let err {
                    Text(err).font(NexType.caption.font).foregroundColor(NexColors.warning)
                }
            }
            .navigationTitle("发起群聊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") { Task { await create() } }
                        .disabled(name.isEmpty || selected.isEmpty || busy)
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do { friends = try await MsgApi.friendList() }
        catch { err = "好友加载失败：\(error.localizedDescription)" }
    }

    private func create() async {
        busy = true; err = nil
        defer { busy = false }
        // 契约（安卓 groupCreate）：首位成员是群主（type 2），creator/owner = members.first
        let memberIds = [ChatEngine.shared.ownerId] + selected.sorted()
        do {
            let g = try await SocialApi.groupCreate(
                name: name, avatar: "", description: "", members: memberIds)
            await MainActor.run {
                if let g {
                    onCreated?(g)
                    dismiss()
                } else {
                    err = "创建返回为空，请重试"
                }
            }
        } catch {
            await MainActor.run { err = "创建失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 群信息 / 管理

struct GroupInfoView: View {
    let groupId: String
    @Environment(\.dismiss) private var dismiss
    @State private var group: SocialApi.GroupInfo?
    @State private var loading = false
    @State private var busy = false
    @State private var err: String?
    @State private var toast: String?

    @State private var editName = false
    @State private var editNotice = false
    @State private var editText = ""
    @State private var showInvite = false
    @State private var showQr = false
    @State private var confirmQuit = false
    @State private var confirmDismiss = false
    @State private var nickTarget: SocialApi.GroupMember?   // 群昵称编辑目标（memberId 空 = 自己）
    @State private var nickText = ""
    @State private var muteOn = false

    private var isOwner: Bool {
        group != nil && group?.ownerId() == ChatEngine.shared.ownerId
    }

    /// 禁言权限：群主或管理员（服务端同口径）
    private var canMute: Bool {
        guard let g = group else { return false }
        let me = ChatEngine.shared.ownerId
        return g.ownerId() == me || g.members.contains { $0.memberId == me && $0.manager }
    }

    var body: some View {
        List {
            if let g = group {
                Section {
                    HStack(spacing: 14) {
                        AvatarBadge(name: g.name, url: g.avatar, size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(g.name.isEmpty ? "未命名群聊" : g.name)
                                .font(NexType.title.font)
                                .foregroundColor(NexColors.textPrimary)
                            Text("共 \(g.members.count) 人")
                                .font(NexType.caption.font)
                                .foregroundColor(NexColors.textHint)
                        }
                    }
                    .padding(.vertical, 4)
                    Button { editText = g.name; editName = true } label: {
                        row("修改群名", "pencil")
                    }
                    Button { editText = g.notice; editNotice = true } label: {
                        row("群公告", "megaphone")
                    }
                    if !g.notice.isEmpty {
                        Text(g.notice)
                            .font(NexType.caption.font)
                            .foregroundColor(NexColors.textHint)
                    }
                    if canMute {
                        Toggle(isOn: $muteOn) {
                            row("全员禁言", "speaker.slash")
                        }
                        .disabled(busy)
                        .onChange(of: muteOn) { on in
                            Task {
                                await run(on ? "开启全员禁言" : "关闭全员禁言") {
                                    try await SocialApi.groupMuteAll(groupId: groupId, on)
                                }
                                if err != nil { muteOn = group?.muteAll ?? false } // 失败回拨
                            }
                        }
                    }
                    Button { showQr = true } label: {
                        row("群二维码", "qrcode")
                    }
                }
                Section("成员") {
                    Button { showInvite = true } label: {
                        row("添加成员", "person.badge.plus")
                    }
                    ForEach(g.members, id: \.memberId) { m in
                        HStack(spacing: 10) {
                            AvatarBadge(name: m.name.isEmpty ? m.memberId : m.name,
                                        url: m.avatar, size: 36)
                            Text(m.name.isEmpty ? m.memberId : m.name)
                                .font(NexType.body.font)
                                .foregroundColor(NexColors.textPrimary)
                            if m.type == 2 {
                                Text("群主").font(NexType.caption.font).foregroundColor(.orange)
                            } else if m.manager {
                                Text("管理员").font(NexType.caption.font).foregroundColor(.blue)
                            }
                            Spacer()
                            // 群昵称：本人可改自己（memberId 空=自己）；群主可改任意成员（契约同服务端）
                            if isOwner || m.memberId == ChatEngine.shared.ownerId {
                                Menu {
                                    Button("修改群昵称") {
                                        nickText = m.name
                                        nickTarget = m
                                    }
                                    if isOwner, m.memberId != ChatEngine.shared.ownerId {
                                        Button(m.manager ? "撤销管理员" : "设为管理员") {
                                            Task { await setManager(m, on: !m.manager) }
                                        }
                                        Button("转让群主") { Task { await transfer(m) } }
                                        Button("移出群聊", role: .destructive) {
                                            Task { await kick(m) }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .foregroundColor(NexColors.textSecondary)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button(role: .destructive) { confirmQuit = true } label: {
                        row("退出群聊", "rectangle.portrait.and.arrow.right")
                    }
                    if isOwner {
                        Button(role: .destructive) { confirmDismiss = true } label: {
                            row("解散群聊", "trash")
                        }
                    }
                }
            }
            if let err {
                Text(err).font(NexType.caption.font).foregroundColor(NexColors.warning)
            }
            if let toast {
                Text(toast).font(NexType.caption.font).foregroundColor(.green)
            }
        }
        .overlay { if loading && group == nil { ProgressView() } }
        .navigationTitle("群聊信息")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .alert("修改群名", isPresented: $editName) {
            TextField("群名称", text: $editText)
            Button("保存") { Task { await modify(name: editText) } }
            Button("取消", role: .cancel) {}
        }
        .alert("群公告", isPresented: $editNotice) {
            TextField("公告内容", text: $editText)
            Button("保存") { Task { await saveNotice(editText) } }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showInvite) {
            GroupInviteView(groupId: groupId, existing: group?.members.map(\.memberId) ?? [])
        }
        .sheet(isPresented: $showQr) {
            GroupQrView(groupId: groupId, groupName: group?.name ?? "")
        }
        .alert("修改群昵称", isPresented: Binding(
            get: { nickTarget != nil },
            set: { if !$0 { nickTarget = nil } })) {
            TextField("群昵称（留空恢复用户名）", text: $nickText)
            Button("保存") {
                let target = nickTarget
                let text = nickText
                nickTarget = nil
                Task {
                    // memberId 空 = 改自己（契约同服务端 GroupMemberNicknameReq）
                    let mid = (target?.memberId == ChatEngine.shared.ownerId) ? "" : (target?.memberId ?? "")
                    await run("群昵称保存") {
                        try await SocialApi.groupMemberNickname(
                            groupId: groupId, memberId: mid, nickname: text)
                    }
                }
            }
            Button("取消", role: .cancel) { nickTarget = nil }
        }
        .alert("退出群聊？", isPresented: $confirmQuit) {
            Button("退出", role: .destructive) { Task { await quit() } }
            Button("取消", role: .cancel) {}
        }
        .alert("解散群聊？不可恢复", isPresented: $confirmDismiss) {
            Button("解散", role: .destructive) { Task { await dismissGroup() } }
            Button("取消", role: .cancel) {}
        }
    }

    private func row(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundColor(NexColors.textSecondary)
                .frame(width: 20)
            Text(title).font(NexType.body.font).foregroundColor(NexColors.textPrimary)
            Spacer()
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        err = nil
        do {
            let g = try await SocialApi.groupById(groupId)
            group = g
            muteOn = g?.muteAll ?? false
        } catch { err = "加载失败：\(error.localizedDescription)" }
    }

    private func run(_ what: String, _ op: @escaping () async throws -> Void) async {
        busy = true; err = nil; toast = nil
        defer { busy = false }
        do {
            try await op()
            await MainActor.run { toast = what + "成功" }
            await load()
        } catch {
            await MainActor.run { err = "\(what)失败：\(error.localizedDescription)" }
        }
    }

    private func modify(name: String) async {
        guard let g = group else { return }
        await run("改名") {
            // 契约：全量四字段回填（安卓 groupModify 同款）
            try await SocialApi.groupModify(operator: ChatEngine.shared.ownerId,
                groupId: groupId, type: g.type, name: name,
                avatar: g.avatar, notice: g.notice, description: g.description)
        }
    }

    private func saveNotice(_ text: String) async {
        await run("公告保存") {
            try await SocialApi.groupNotice(operator: ChatEngine.shared.ownerId,
                                            groupId: groupId, notice: text)
        }
    }

    private func setManager(_ m: SocialApi.GroupMember, on: Bool) async {
        await run(on ? "设管理员" : "撤管理员") {
            try await SocialApi.groupSetManager(operator: ChatEngine.shared.ownerId,
                                                groupId: groupId, memberId: m.memberId, on)
        }
    }

    private func transfer(_ m: SocialApi.GroupMember) async {
        await run("转让群主") {
            try await SocialApi.groupTransfer(operator: ChatEngine.shared.ownerId,
                                              groupId: groupId, newOwner: m.memberId)
        }
    }

    private func kick(_ m: SocialApi.GroupMember) async {
        await run("移出成员") {
            try await SocialApi.groupRemoveMember(operator: ChatEngine.shared.ownerId,
                                                  groupId: groupId, uid: m.memberId)
        }
    }

    private func quit() async {
        await run("退群") {
            try await SocialApi.groupQuit(groupId: groupId, uid: ChatEngine.shared.ownerId)
        }
        dismiss()
    }

    private func dismissGroup() async {
        await run("解散") {
            try await SocialApi.groupDismiss(groupId: groupId, operator: ChatEngine.shared.ownerId)
        }
        dismiss()
    }
}

// MARK: - 邀请进群（好友多选，排除已在群成员）

struct GroupInviteView: View {
    let groupId: String
    var existing: [String] = []
    @Environment(\.dismiss) private var dismiss
    @State private var friends: [MsgApi.FriendItem] = []
    @State private var selected = Set<String>()
    @State private var busy = false
    @State private var msg: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(friends.filter { !existing.contains($0.openId) }, id: \.openId) { f in
                        Button {
                            if selected.contains(f.openId) { selected.remove(f.openId) }
                            else { selected.insert(f.openId) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected.contains(f.openId)
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selected.contains(f.openId) ? .blue : NexColors.textHint)
                                AvatarBadge(name: f.name, url: f.avatar, size: 36)
                                Text(f.name.isEmpty ? f.openId : f.name)
                                    .font(NexType.body.font)
                                    .foregroundColor(NexColors.textPrimary)
                                Spacer()
                            }
                        }
                    }
                }
                if let msg {
                    Text(msg).font(NexType.caption.font).foregroundColor(NexColors.warning)
                }
            }
            .navigationTitle("添加成员")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("邀请(\(selected.count))") { Task { await invite() } }
                        .disabled(selected.isEmpty || busy)
                }
            }
            .task {
                do { friends = try await MsgApi.friendList() }
                catch { msg = "好友加载失败：\(error.localizedDescription)" }
            }
        }
    }

    private func invite() async {
        busy = true; msg = nil
        defer { busy = false }
        do {
            let r = try await SocialApi.groupInvite(
                operator: ChatEngine.shared.ownerId, groupId: groupId,
                memberIds: Array(selected))
            await MainActor.run {
                msg = r.rejected.isEmpty ? "邀请已发送"
                    : "已邀请 \(r.pending.count) 人，\(r.rejected.count) 人被拒"
                if r.rejected.isEmpty { dismiss() }
            }
        } catch {
            await MainActor.run { msg = "邀请失败：\(error.localizedDescription)" }
        }
    }
}

// MARK: - 群二维码（契约对齐安卓 GroupQrScreen：服务端只给内容串，客户端渲染）

struct GroupQrView: View {
    let groupId: String
    var groupName: String = ""
    @Environment(\.dismiss) private var dismiss
    @State private var qr: SocialApi.GroupQr?
    @State private var loading = true
    @State private var err: String?

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Button("关闭") { dismiss() }
                Spacer()
                Text("群二维码").font(NexType.title.font)
                Spacer()
                // 占位保持标题居中
                Text(" ").opacity(0)
            }
            .padding(.horizontal)
            .padding(.top, 16)

            VStack(spacing: 16) {
                Text(qr?.groupName.isEmpty == false ? qr!.groupName : (groupName.isEmpty ? "群聊" : groupName))
                    .font(NexType.title.font)
                    .foregroundColor(NexColors.textPrimary)
                if loading {
                    ProgressView().frame(width: 240, height: 240)
                } else if let image = qrImage(qr?.qrContent ?? "") {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .accessibilityLabel("群二维码")
                } else {
                    Text(err ?? "二维码获取失败")
                        .font(NexType.body.font)
                        .foregroundColor(NexColors.textHint)
                        .frame(width: 240, height: 240)
                }
                if let q = qr {
                    Text(q.expireSeconds > 0
                         ? "有效期 \(q.expireSeconds / 60) 分钟，过期后可刷新"
                         : "扫一扫上面的二维码，加入群聊")
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.textHint)
                }
            }
            .padding(28)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            )

            HStack(spacing: 14) {
                Button {
                    Task { await fetch() }
                } label: {
                    Text("刷新")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal)
            Spacer()
        }
        .task { await fetch() }
    }

    private func fetch() async {
        loading = true
        defer { loading = false }
        err = nil
        do { qr = try await SocialApi.groupQrCode(groupId: groupId) }
        catch {
            err = "获取失败：\(error.localizedDescription)"
            qr = nil
        }
    }

    /// 内容串 → UIImage（CoreImage CIQRCodeGenerator；放大走 interpolation(.none)）
    private func qrImage(_ content: String) -> UIImage? {
        guard !content.isEmpty,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(content.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let context = CIContext()
        guard let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
