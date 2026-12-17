# NexLink iOS（M0 骨架）

与安卓端功能一致的 iOS 客户端。方案见 `../doc/ios-客户端方案与开发计划.md`，测试计划见 `../doc/ios-测试计划.md`。

**已拍板决议（2026-12-16 军）**：Swift + SwiftUI（iOS 16+）；仅模拟器测试（无真机/无分发/APNs 不做）；
代码在 Windows 编写，编译与模拟器验证走 GitHub Actions 免费 macOS runner。

## 结构

```
ios/
  project.yml          XcodeGen 工程描述（.pbxproj 由它生成，禁止手写）
  ci.yml               CI 工作流（推送时复制为镜像仓库 .github/workflows/ci.yml）
  NexLink/             App 源码
    App/               入口、Session（登录态）
    Features/Login/    登录页（M0 UI 占位，M1 接接口）
    Core/Theme/        NexColors/NexType/NexShape（逐值对齐安卓 Theme.kt）
  NexLinkTests/        L0 单测（主题一致性；后续加 protobuf 字段号对拍）
```

## 本地构建（Mac / CI）

```bash
brew install xcodegen
xcodegen generate
xcodebuild test -project NexLink.xcodeproj -scheme NexLink \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=latest'
```

## 开发规则

1. **安卓为规格**：行为与安卓 1.0.12 不一致时先判安卓是否合理；安卓合理改 iOS，安卓本身有缺陷则两端各记、安卓先修。
2. **主题 token 唯一来源**：`NexLink/Core/Theme/NexTheme.swift`，逐值对齐安卓 `ui/theme/Theme.kt`，ThemeTests 锁死。
3. **源码本体在本仓库**（teamtalk/ios），GitHub 镜像仓库仅用于 CI，由 `run/push_ios_mirror.py` 推送；镜像仓库严禁包含密钥与服务端代码。
4. protobuf 字段号是契约：移植时逐字段核对 `android/app/src/main/java/com/nexlink/im/proto/Messages.kt`（voip=22、jsonContent=23 等）。

## 进度

- **M0 ✅**（2026-12-17）：工程骨架/主题/登录页 UI/CI 工作流。
- **M1 ✅ 代码完成**（2026-12-18，待 CI 首编译验证）：
  - `Core/Config.swift`：端点 + ResultEntity 信封 + 错误码（00012/00015）
  - `Core/Network/HttpClient.swift`：URLSession 异步（IO+JSON 全后台线程，符合军的主线程规矩）；
    鉴权 `Cookie: _a`；401 → 单飞续期（NSLock 互斥，并发共享一个 Task）→ 原请求重放一次；
    GET 重放防递归；**URL(string:relativeTo:) 会丢基址路径段（/im-subscriber），必须字符串拼接**
  - `Core/Auth/TokenStore.swift`：凭据持久化（UserDefaults，上架前换 Keychain，接口不变）
  - `Core/Auth/AuthService.swift`：登录/续期/启动恢复；**断网≠掉登录**（续期网络失败仍离线恢复）
  - `App/Session.swift`：booting → loggedOut/loggedIn 状态机 + offline 横幅
  - `NexLinkTests/AuthLogicTests.swift`：L0 信封解析/过期计算/错误文案
- 契约来源：`run/ios_l1_auth.py` 生产验证（登录/错密码 00012/续期轮换/旧 refreshToken 失效 00015/新 token 调业务接口）。
