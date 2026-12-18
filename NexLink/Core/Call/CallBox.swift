import Foundation
import AgoraRtcKit

/// RTC 引擎抽象（M5）。把 Agora SDK 的全部 API 签名收拢在本文件：
/// CI 编译错只可能出在这里，CallManager 与测试不直接碰 Agora。
///
/// 契约对齐安卓 CallManager（voice-sdk 4.6.4）：
/// - 通信频道 + 音频 only + 麦克风上行
/// - userAccount 进频道（uid = openId，服务端 token 按账号签发）
/// - 测试模式 token 为空 → 传 nil（声网要求空串换 nil）
protocol CallEngineBox: AnyObject {
    var onSelfJoined: (() -> Void)? { get set }
    var onPeerJoined: (() -> Void)? { get set }
    var onPeerLost: (() -> Void)? { get set }
    var onError: ((Int) -> Void)? { get set }
    func setup(appId: String)
    func join(channel: String, account: String, token: String)
    func leave()
    func setMuted(_ muted: Bool)
    func destroy()
}

/// 生产实现（声网 4.x）
final class AgoraCallBox: NSObject, CallEngineBox, AgoraRtcEngineDelegate {
    var onSelfJoined: (() -> Void)?
    var onPeerJoined: (() -> Void)?
    var onPeerLost: (() -> Void)?
    var onError: ((Int) -> Void)?

    private var engine: AgoraRtcEngineKit?

    func setup(appId: String) {
        guard engine == nil, !appId.isEmpty else { return }
        let cfg = AgoraRtcEngineConfig()
        cfg.appId = appId
        engine = AgoraRtcEngineKit.sharedEngine(with: cfg, delegate: self)
        engine?.setChannelProfile(.communication)
        engine?.enableAudio()
        engine?.disableVideo()
    }

    func join(channel: String, account: String, token: String) {
        guard let e = engine else { return }
        let opts = AgoraRtcChannelMediaOptions()
        opts.channelProfile = .communication
        opts.clientRoleType = .broadcaster
        // 4.6.x Swift 桥接：这些属性是 Bool（Objective-C BOOL），不是 NSNumber
        opts.autoSubscribeAudio = true
        opts.publishMicrophoneTrack = true
        opts.autoSubscribeVideo = false
        opts.publishCameraTrack = false
        // 4.x [4/4] 变体：Swift 桥接标签顺序 byToken:channelId:userAccount:（ObjC selector
        // joinChannelByToken:channelId:userAccount:mediaOptions:joinSuccessBlock），
        // 无 delegate 参数，回调统一走 sharedEngine 注册的 delegate
        _ = e.joinChannel(byToken: token.isEmpty ? nil : token,
                          channelId: channel,
                          userAccount: account,
                          mediaOptions: opts,
                          joinSuccess: nil)
    }

    func leave() {
        engine?.leaveChannel(nil)
    }

    func setMuted(_ muted: Bool) {
        engine?.muteLocalAudioStream(muted)
    }

    func destroy() {
        AgoraRtcEngineKit.destroy()
        engine = nil
    }

    // MARK: AgoraRtcEngineDelegate

    func rtcEngine(_ engine: AgoraRtcEngineKit, didJoinChannel channelId: String,
                   withUid uid: UInt, elapsed: Int) {
        onSelfJoined?()
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, didJoinedOfUid uid: UInt, elapsed: Int) {
        onPeerJoined?()
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, didOfflineOfUid uid: UInt,
                   reason: AgoraUserOfflineReason) {
        onPeerLost?()
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, didOccurError errorCode: AgoraErrorCode) {
        onError?(errorCode.rawValue)
    }
}

/// 测试替身：不连声网，join 即回调 self joined（CallTests 驱动状态机用）
final class NoopCallBox: CallEngineBox {
    var onSelfJoined: (() -> Void)?
    var onPeerJoined: (() -> Void)?
    var onPeerLost: (() -> Void)?
    var onError: ((Int) -> Void)?
    func setup(appId: String) {}
    func join(channel: String, account: String, token: String) { onSelfJoined?() }
    func leave() {}
    func setMuted(_ muted: Bool) {}
    func destroy() {}
}
