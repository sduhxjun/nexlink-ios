import Foundation

/// WebSocket 长连接（逐行移植安卓 `net/WsClient.kt`，对齐 pc-client WebSocketClientManager
/// + 服务端 im-connect 契约）：
/// - 握手 URL 带 accountId/appId/clientType/device/name/clientVersion，头 X-TT-token
/// - 握手成功先收文本 "connected"
/// - 服务端 30s 读空闲发文本 "ping"，客户端回二进制 "ping"（服务端 isHeartbeatPong 认这个，
///   回包同时续期在线 TTL 与 token）
/// - 业务帧 = 二进制裸 ProtoMsg protobuf
/// - 自动重连：间隔 3s 无限次；握手 401 → 静默续期再连，续不到才算登录失效
/// - watchdog：10s 巡检，60s 无任何数据强断重连（半死连接兜底）
final class WsClient {

    enum Event {
        case connected
        case disconnected
        case authExpired          // 续期失败，登录态失效 → 回登录页
        case forceQuit            // N_FORCE_QUIT（M2 接收，处理在引擎）
        case proto(Messages.PProtoMsg)
    }

    /// 事件回调（引擎层注册）；在 URLSession 回调线程触发，消费方自行跳主线程
    var onEvent: ((Event) -> Void)?

    private(set) var isConnected = false
    private let lock = NSLock()

    private var ws: URLSessionWebSocketTask?
    private var session: URLSession?
    private let state = WsState()
    private var reconnectWork: DispatchWorkItem?
    private var watchdog: DispatchSourceTimer?
    private var lastReceivedAt: Int64 = 0
    /// 握手响应码捕获（URLSessionWebSocketTask 拿不到 HTTP 状态，靠 dataDelegate 截获）
    fileprivate var lastHandshakeStatus: Int = 0

    private let cred: () -> StoredCredential?

    init(credentialProvider: @escaping () -> StoredCredential?) {
        self.cred = credentialProvider
    }

    // MARK: - 状态

    private final class WsState {
        var wantConnected = false
        var kicked = false
    }

    // MARK: - 生命周期

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !state.wantConnected else { return }
        state.wantConnected = true
        state.kicked = false
        connect()
        startWatchdog()
    }

    func stop() {
        lock.lock()
        state.wantConnected = false
        state.kicked = true
        reconnectWork?.cancel()
        reconnectWork = nil
        lock.unlock()
        stopWatchdog()
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        session?.invalidateAndCancel()
        session = nil
        setConnected(false)
    }

    /// 发送业务帧（二进制 PProtoMsg）
    func send(_ msg: Messages.PProtoMsg) -> Bool {
        guard let ws else { return false }
        ws.send(.data(Messages.encodeProtoMsg(msg))) { _ in }
        return true
    }

    func sendRaw(_ bytes: Data) {
        ws?.send(.data(bytes)) { _ in }
    }

    // MARK: - 连接

    private func connect() {
        guard state.wantConnected, let c = cred(), !c.token.isEmpty else { return }
        lastHandshakeStatus = 0
        // 旧会话先失效（防连接风暴期的 session 泄漏）
        session?.invalidateAndCancel()
        session = nil
        var comps = URLComponents(string: Config.wsUrl)
        comps?.queryItems = [
            URLQueryItem(name: "accountId", value: c.openId),
            URLQueryItem(name: "appId", value: Config.appId),
            URLQueryItem(name: "clientType", value: Config.clientType),
            URLQueryItem(name: "device", value: DeviceId.deviceId),
            URLQueryItem(name: "name", value: c.userName),
            URLQueryItem(name: "clientVersion", value: Config.clientVersion),
        ]
        guard let url = comps?.url else { scheduleReconnect(); return }
        var req = URLRequest(url: url)
        req.setValue(c.token, forHTTPHeaderField: "X-TT-token")
        req.timeoutInterval = 10

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        let delegate = HandshakeDelegate(owner: self)
        let s = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        session = s
        let task = s.webSocketTask(with: req)
        ws = task
        task.resume()
        receiveLoop(task)
    }

    private func scheduleReconnect() {
        setConnected(false)
        guard state.wantConnected, !state.kicked else { return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        reconnectWork = work
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: - 接收循环（URLSessionWebSocketTask 需要递归 receive 才能持续收帧）

    private func receiveLoop(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let msg):
                self.touchReceived()
                switch msg {
                case .string(let text):
                    if text == "connected" {
                        // 服务端握手问候
                    } else if text == "ping" {
                        // 服务端心跳：回二进制原文 "ping"，服务端据此续期会话与 token
                        self.sendRaw(Data("ping".utf8))
                    }
                case .data(let data):
                    if data.count == 4 && data == Data("ping".utf8) {
                        self.sendRaw(data)          // 原样回 pong
                    } else {
                        let m = Messages.decodeProtoMsg(data)
                        self.onEvent?(.proto(m))
                    }
                @unknown default: break
                }
                if task === self.ws { self.receiveLoop(task) }
            case .failure(let error):
                let status = self.lastHandshakeStatus
                self.setConnected(false)
                self.onEvent?(.disconnected)
                if status == 401 {
                    // 握手 401：token 过期。先静默续期再重连，续不到才算登录失效——
                    // 直接踢回登录页会让用户莫名其妙掉线（12h 到点就掉）
                    Task { [weak self] in
                        guard let self else { return }
                        let ok = (try? await HttpClient.shared.refreshCredential()) != nil
                        if ok && self.state.wantConnected {
                            self.connect()
                        } else {
                            self.lock.lock()
                            self.state.wantConnected = false
                            self.state.kicked = true
                            self.lock.unlock()
                            self.onEvent?(.authExpired)
                        }
                    }
                    return
                }
                self.scheduleReconnect()
                _ = error
            }
        }
    }

    // MARK: - watchdog（10s 巡检，60s 无数据强断重连）

    private func startWatchdog() {
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        t.schedule(deadline: .now() + 10, repeating: 10)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let last = self.lastReceivedAt
            let connected = self.isConnected
            self.lock.unlock()
            if last > 0 && connected {
                let idleMs = Int64(Date().timeIntervalSince1970 * 1000) - last
                if idleMs > 60_000 {
                    self.ws?.cancel(with: .goingAway, reason: Data("watchdog".utf8))
                }
            }
        }
        t.resume()
        watchdog = t
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }

    private func touchReceived() {
        lock.lock()
        lastReceivedAt = Int64(Date().timeIntervalSince1970 * 1000)
        lock.unlock()
        if !isConnected { setConnected(true) }
    }

    private func setConnected(_ v: Bool) {
        lock.lock()
        let changed = isConnected != v
        isConnected = v
        lock.unlock()
        if changed && v { onEvent?(.connected) }
    }
}

/// 握手状态码截获：webSocketTask 的握手响应会先过 dataTask didReceive
final class HandshakeDelegate: NSObject, URLSessionDataDelegate {
    weak var owner: WsClient?

    init(owner: WsClient) { self.owner = owner }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            owner?.lastHandshakeStatus = http.statusCode
        }
        completionHandler(.allow)
    }
}

/// 设备 ID（首启生成持久化，对齐安卓 AppConfig.deviceId）
enum DeviceId {
    static var deviceId: String = {
        let k = "nexlink.deviceId"
        if let v = UserDefaults.standard.string(forKey: k) { return v }
        let v = UUID().uuidString
        UserDefaults.standard.set(v, forKey: k)
        return v
    }()
}
