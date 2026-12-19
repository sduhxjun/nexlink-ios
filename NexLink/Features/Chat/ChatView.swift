import SwiftUI
import Combine
import PhotosUI
import AVKit
import UniformTypeIdentifiers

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
    // M4：媒体（附件面板 / 选图 / 选视频 / 选文件 / 语音）
    @State private var attachOpen = false
    @State private var fileOpen = false
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var videoItem: PhotosPickerItem? = nil
    @State private var voiceMode = false
    @State private var recording = false
    @State private var recordingSecs = 0
    @State private var recorder = VoiceRecorder()
    @State private var recordTask: Task<Void, Never>? = nil
    @State private var previewImage: String? = nil
    @State private var previewVideo: String? = nil
    @State private var shareFile: URL? = nil
    @State private var voiceTick = false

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
        .toolbar {
            if conv.type == ConvType.P2P {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        CallManager.shared.startCall(peer: conv.peerId, name: conv.peerName)
                    } label: {
                        Image(systemName: "phone")
                            .font(.system(size: 17))
                            .foregroundColor(NexColors.brand)
                    }
                }
            }
            if conv.type == ConvType.GROUP {
                // M8：群聊 → 群信息/管理页（群 id = 会话 peerId）
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink(destination: GroupInfoView(groupId: conv.peerId)) {
                        Image(systemName: "person.3")
                            .font(.system(size: 15))
                            .foregroundColor(NexColors.brand)
                    }
                }
            }
        }
        .onAppear(perform: setup)
        .onDisappear(perform: teardown)
        // M4：附件面板 / 文件选择 / 大图预览 / 视频播放 / 文件分享 / 上传失败提示
        .sheet(isPresented: $attachOpen) { attachSheet }
        .fileImporter(isPresented: $fileOpen, allowedContentTypes: [.item],
                      allowsMultipleSelection: false, onCompletion: handleFilePicked)
        .fullScreenCover(isPresented: Binding(get: { previewImage != nil },
                                              set: { if !$0 { previewImage = nil } })) {
            ImagePreview(url: previewImage ?? "")
        }
        .fullScreenCover(isPresented: Binding(get: { previewVideo != nil },
                                              set: { if !$0 { previewVideo = nil } })) {
            if let v = previewVideo, let u = URL(string: v) {
                VideoPlayer(player: AVPlayer(url: u))
                    .ignoresSafeArea()
                    .background(Color.black)
            }
        }
        .sheet(isPresented: Binding(get: { shareFile != nil },
                                    set: { if !$0 { shareFile = nil } })) {
            if let f = shareFile { ShareSheet(items: [f]) }
        }
        .alert("发送失败", isPresented: Binding(get: { engine.mediaError != nil },
                                              set: { if !$0 { engine.mediaError = nil } })) {
            Button("好的", role: .cancel) {}
        } message: { Text(engine.mediaError ?? "") }
        .onChange(of: photoItem) { newItem in
            guard let item = newItem else { return }
            photoItem = nil
            attachOpen = false
            item.loadTransferable(type: Data.self) { result in
                if case .success(let data) = result, let data, !data.isEmpty {
                    let name = "img_\(Int(Date().timeIntervalSince1970)).jpg"
                    engine.uploadAndSendImage(conv, data: data, name: name)
                }
            }
        }
        .onChange(of: videoItem) { newItem in
            guard let item = newItem else { return }
            videoItem = nil
            attachOpen = false
            item.loadTransferable(type: Data.self) { result in
                if case .success(let data) = result, let data, !data.isEmpty {
                    let name = "video_\(Int(Date().timeIntervalSince1970)).mp4"
                    Task {
                        let thumbs = await MediaKit.videoThumbnails(data)
                        engine.uploadAndSendVideo(conv, data: data, name: name, thumbs: thumbs)
                    }
                }
            }
        }
        .onChange(of: voiceTick) { _ in
            if recording { recordingSecs += 1 }
        }
    }

    // MARK: - 数据流

    private func setup() {
        engine.activeConv = conv.sessionId
        engine.markRead(conv.sessionId)
        reload()
        // 语音播放状态变化刷新气泡（MediaKit 单实例回调；@State 外部存储可跨闭包写）
        MediaKit.voicePlayer.onStateChange = {
            voiceTick.toggle()
        }
        engine.uiEvents
            .receive(on: DispatchQueue.main)
            .sink { convId in
                guard convId == conv.sessionId else { return }
                reload()
            }
            .store(in: &cancellables)
    }

    private func teardown() {
        if engine.activeConv == conv.sessionId { engine.activeConv = "" }
        stopRecordingIfAny()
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

    /// 语音播放中的消息 URL；读 voiceTick 使 body 注册依赖（播放状态变化触发重绘）
    private var voicePlayingMid: String {
        _ = voiceTick
        return MediaKit.voicePlayer.playingUrl
    }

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
                    .contextMenu {
                        // M8 收藏：POST /favorite/add {userId, sid, mid}（安卓 favoriteAdd 同款）
                        Button {
                            let sid = m.sid
                            Task { try? await SocialApi.favoriteAdd(sid: sid) }
                        } label: {
                            Label("收藏", systemImage: "star")
                        }
                    }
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
            FileBubble(m: m, mine: mine) {
                if let u = URL(string: m.mediaUrl) {
                    Task {
                        shareFile = try? await MediaKit.cachedRemote(u)
                    }
                }
            }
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
        case Messages.T_IMAGE:
            ImageBubble(m: m) { previewImage = m.mediaUrl.isEmpty ? m.thumbUrl : m.mediaUrl }
        case Messages.T_VOICE:
            VoiceBubble(m: m, mine: mine, playing: voicePlayingMid == m.mediaUrl) {
                MediaKit.voicePlayer.toggle(m.mediaUrl)
            }
        case Messages.T_VIDEO:
            VideoBubble(m: m) { previewVideo = m.mediaUrl }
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
            // 语音/键盘切换
            Button {
                stopRecordingIfAny()
                voiceMode.toggle()
            } label: {
                Image(systemName: voiceMode ? "keyboard" : "mic")
                    .font(.system(size: 18))
                    .foregroundColor(NexColors.textSecondary)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)

            if voiceMode {
                // 按住说话简化为点按开始/点按发送（对齐安卓 ChatRecorder 点按切换）
                Button {
                    if recording {
                        sendVoiceIfAny()
                    } else {
                        startRecording()
                    }
                } label: {
                    Text(recording ? "停止并发送 (\(recordingSecs)s)" : "点按录音")
                        .font(NexType.bodyReg.font)
                        .foregroundColor(recording ? NexColors.danger : NexColors.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(RoundedRectangle(cornerRadius: 18).fill(NexColors.card2))
                }
                .buttonStyle(.plain)
            } else {
                TextField("发消息…", text: $draft, axis: .vertical)
                    .font(NexType.bodyReg.font)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 18).fill(NexColors.card2))
            }

            // 附件
            Button {
                attachOpen = true
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 20))
                    .foregroundColor(NexColors.textSecondary)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)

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

    // MARK: - 附件面板（M4：图片 / 视频走系统 PhotosPicker，文件走 fileImporter）

    private var attachSheet: some View {
        VStack(spacing: 6) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                attachRow("photo", "图片")
            }
            .buttonStyle(.plain)
            PhotosPicker(selection: $videoItem, matching: .videos) {
                attachRow("video", "视频")
            }
            .buttonStyle(.plain)
            Button {
                attachOpen = false
                fileOpen = true
            } label: {
                attachRow("doc", "文件")
            }
            .buttonStyle(.plain)
            Button {
                attachOpen = false
            } label: {
                attachRow("xmark.circle", "取消")
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.top, 24)
        .padding(.horizontal, 16)
        .presentationDetents([.height(240)])
        .background(NexColors.card)
    }

    private func attachRow(_ icon: String, _ label: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundColor(NexColors.brand)
                .frame(width: 28)
            Text(label)
                .font(NexType.bodyReg.font)
                .foregroundColor(NexColors.textPrimary)
            Spacer()
        }
        .frame(minHeight: 48)
    }

    private func handleFilePicked(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            engine.mediaError = "读取文件失败"
            return
        }
        let name = url.lastPathComponent
        engine.uploadAndSendFile(conv, data: data, name: name)
    }

    // MARK: - 语音（点按开始 / 点按停止并发送；不足 1s 丢弃）

    private func startRecording() {
        do {
            try recorder.start()
            recording = true
            recordingSecs = 0
            recordTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    voiceTick.toggle()
                }
            }
        } catch {
            engine.mediaError = "录音失败：\(error.localizedDescription)"
        }
    }

    private func sendVoiceIfAny() {
        recordTask?.cancel(); recordTask = nil
        recording = false
        guard let out = recorder.stop() else { return }   // <1s 误触丢弃
        engine.uploadAndSendVoice(conv, data: out.data, durationSec: out.seconds)
    }

    private func stopRecordingIfAny() {
        guard recording else { return }
        recordTask?.cancel(); recordTask = nil
        recording = false
        _ = recorder.stop()
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""          // 发送后显式清空（12-17 记忆坑：不清草稿重进会话回填）
        // 军规矩：落库/发送全走后台（UI 只改 draft 并触发）
        Task { engine.sendText(conv, text) }
    }

    // MARK: - 时间格式（三口径·气泡口径，M7 对齐安卓 TimeFmt.bubbleTime）

    private func bubbleTime(_ ms: Int64) -> String {
        TimeFmt.bubbleTime(ms)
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
    let onTap: () -> Void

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
        .onTapGesture(perform: onTap)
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

/// 图片气泡（M7：/im-server/ 下载必须带 Cookie _a，AsyncImage 无法加 header →
/// 走 MediaKit.remoteImage 带鉴权下载缓存；点开大图）
struct ImageBubble: View {
    let m: MessageEntity
    let onTap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable().scaledToFill()
            } else {
                placeholder("photo")
            }
        }
        .frame(maxWidth: 180, maxHeight: 240)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture(perform: onTap)
        .task {
            let raw = m.thumbUrl.isEmpty ? m.mediaUrl : m.thumbUrl
            image = await MediaKit.remoteImage(raw)
        }
    }

    private func placeholder(_ icon: String) -> some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(NexColors.card2)
            .frame(width: 140, height: 100)
            .overlay(Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundColor(NexColors.textHint))
    }
}

/// 视频气泡（双遮罩：移动端优先小图 miniThumbUrl，回退 thumbUrl；点开播放）
struct VideoBubble: View {
    let m: MessageEntity
    let onTap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(NexColors.card2)
            }
        }
        .frame(width: 180, height: 110)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            Image(systemName: "play.circle.fill")
                .font(.system(size: 36))
                .foregroundColor(.white.opacity(0.9))
        )
        .onTapGesture(perform: onTap)
        .task {
            let raw = m.miniThumbUrl.isEmpty ? m.thumbUrl : m.miniThumbUrl
            image = await MediaKit.remoteImage(raw)
        }
    }
}

/// 语音气泡（点按播放/暂停；时长对齐安卓 fmtDuration）
struct VoiceBubble: View {
    let m: MessageEntity
    let mine: Bool
    let playing: Bool
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 13))
                .foregroundColor(mine ? NexColors.bubbleMineText : NexColors.brand)
            Text(MsgCodec.fmtDuration(m.duration))
                .font(NexType.bodyReg.font)
                .foregroundColor(mine ? NexColors.bubbleMineText : NexColors.textPrimary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12)
            .fill(mine ? NexColors.bubbleMine : NexColors.bubblePeer))
        .onTapGesture(perform: onTap)
    }
}

/// 大图预览（对齐安卓：大图用原图 mediaUrl；M7 带鉴权下载）
struct ImagePreview: View {
    let url: String
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable().scaledToFit()
                    .ignoresSafeArea()
            } else {
                ProgressView()
                    .ignoresSafeArea()
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18))
                    .foregroundColor(.white)
                    .padding(12)
            }
        }
        .task {
            image = await MediaKit.remoteImage(url)
        }
    }
}

/// UIActivityViewController 包装（文件转发/另存）
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
