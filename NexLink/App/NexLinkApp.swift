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
                case .loggedIn:
                    // M8：主界面改 TabView（对齐安卓 MainActivity：消息/通讯录/社区/我的）
                    TabView {
                        ConversationListView()
                            .tabItem { Label("消息", systemImage: "bubble.left") }
                        ContactsView()
                            .tabItem { Label("通讯录", systemImage: "person.2") }
                        CommunityView()
                            .tabItem { Label("社区", systemImage: "number.square") }
                        MineView()
                            .tabItem { Label("我的", systemImage: "person.crop.circle") }
                    }
                    .environmentObject(session)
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
