import SwiftUI

/// 应用入口（M1：登录态恢复实装）。
/// 导航结构按安卓 MainActivity：登录页 → 主界面（Tab：消息/通讯录/应用中心/我的）。
/// 启动即 restore()：token 未过期直进主界面；过期静默续期；断网保登录态（不回登录页）。
/// M2 起逐块填充；主题仅限 NexColors/NexType/NexShape（对齐安卓 ui/theme/Theme.kt）。
@main
struct NexLinkApp: App {
    @StateObject private var session = Session()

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
                        if session.offline {
                            // 离线横幅（M2：WS onOpen 自动清除）
                            Text("网络不可用，当前为离线模式")
                                .font(NexType.caption.font)
                                .frame(maxWidth: .infinity)
                                .padding(6)
                                .background(NexColors.warning.opacity(0.15))
                                .foregroundColor(NexColors.warning)
                        }
                        // M2 占位：主界面骨架（会话列表）就位后替换
                        Text("已登录：\(name)")
                            .font(NexType.title.font)
                        Button("退出登录") { session.signOut() }
                            .padding(.top, 16)
                    }
                }
            }
            // 启动恢复在首帧后台执行，不阻塞窗口渲染（.task 挂外层 Group，
            // phase 切换分支不会重复触发；restore() 自身幂等）
            .task { await session.restore() }
        }
    }
}
