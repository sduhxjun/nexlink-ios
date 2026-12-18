import SwiftUI

/// 应用入口（M1：登录态恢复实装）。
/// 导航结构按安卓 MainActivity：登录页 → 主界面（Tab：消息/通讯录/应用中心/我的）。
/// 启动即 restore()：token 未过期直进主界面；过期静默续期；断网保登录态（不回登录页）。
/// M2 起逐块填充；主题仅限 NexColors/NexType/NexShape（对齐安卓 ui/theme/Theme.kt）。
@main
struct NexLinkApp: App {
    @StateObject private var session = Session()
    @StateObject private var callManager = CallManager.shared

    var body: some Scene {
        WindowGroup {
            Group {
                switch session.phase {
                case .booting:
                    // 启动恢复中：与安卓一致显示品牌底色，不闪登录页
                    NexColors.loginBg.ignoresSafeArea()
                case .loggedOut:
                    LoginView(session: session)
                        .background(NexColors.loginBg)
                case .loggedIn(let name):
                    VStack(spacing: 0) {
                        // 顶栏（对齐安卓顶栏样式）
                        HStack {
                            Text(name)
                                .font(NexType.title.font)
                                .foregroundColor(NexColors.textPrimary)
                            Spacer()
                            Button("退出登录") { session.signOut() }
                                .font(NexType.caption.font)
                                .foregroundColor(NexColors.textSecondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(NexColors.card)
                        // 会话列表（M2）；聊天页/通讯录/我的在 M3+ 逐块填充
                        ConversationListView()
                    }
                }
            }
            // 启动恢复在首帧后台执行，不阻塞窗口渲染（.task 挂外层 Group，
            // phase 切换分支不会重复触发；restore() 自身幂等）
            .task { await session.restore() }
            // M5：全屏通话页（来电/去电均覆盖主界面；phase 回 idle 自动收起）
            .fullScreenCover(
                isPresented: Binding(
                    get: { callManager.ui.phase != .idle },
                    set: { if !$0 && callManager.ui.phase != .idle { callManager.forceReset() } }
                )) {
                CallView()
            }
        }
    }
}
