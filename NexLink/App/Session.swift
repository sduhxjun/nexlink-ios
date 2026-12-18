import SwiftUI
import Combine

/// 登录态持有者（M1 实装，对齐安卓 `repo/Session.kt`）。
/// 状态机：booting → loggedOut / loggedIn；loggedIn 上叠加 offline 标记。
/// 军规矩落地：**断网 ≠ 掉登录**——只有服务端明确拒绝（00015）才清凭据回登录页；
/// 网络失败走 offline 恢复，主界面顶部橙色横幅（M2 接 WS onOpen 自动清除）。
final class Session: ObservableObject {
    enum Phase: Equatable {
        case booting            // 启动恢复中
        case loggedOut
        case loggedIn(userName: String)
    }

    @Published private(set) var phase: Phase = .booting
    /// 离线标记：登录/恢复时网络失败置 true；M2 WS onOpen 后清除
    @Published private(set) var offline = false
    /// 登录中错误文案（登录页展示）
    @Published var loginError: String?

    private let auth: AuthService

    init(auth: AuthService = .shared) {
        self.auth = auth
    }

    /// 启动自动恢复：token 未过期直进；过期则静默续期；断网保登录态
    func restore() async {
        if let result = await auth.restore() {
            offline = false   // restore 内部对网络失败返回成功即离线恢复，M2 细化
            enterMain(userName: result.userName, openId: result.openId)
        } else {
            phase = .loggedOut
        }
    }

    func signIn(phone: String, password: String) async {
        loginError = nil
        do {
            let result = try await auth.login(phone: phone, password: password)
            offline = false
            enterMain(userName: result.userName, openId: result.openId)
        } catch let e as ApiError {
            loginError = e.userMessage
        } catch {
            loginError = "登录失败，请稍后重试"
        }
    }

    /// 登录成功/恢复成功 → 启动消息引擎（WS + 同步链）
    private func enterMain(userName: String, openId: String) {
        phase = .loggedIn(userName: userName)
        ChatEngine.shared.start(ownerId: openId)
    }

    func signOut() {
        ChatEngine.shared.signOutCleanup()
        auth.logout()
        offline = false
        phase = .loggedOut
    }
}
