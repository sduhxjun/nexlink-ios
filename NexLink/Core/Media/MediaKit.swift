import Foundation
import AVFoundation
import UIKit

/// 媒体工具（M4）：AAC 录音、视频双遮罩抽帧（480/160px，对齐安卓 videoThumbnails）、
/// 远端下载到缓存、语音播放。
enum MediaKit {

    // MARK: - 视频抽帧（对齐安卓：大 480px / 小 160px JPEG；取帧失败返回 nil，不阻塞发送）

    static func videoThumbnails(_ videoData: Data) async -> (big: Data, mini: Data)? {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("vsrc_\(UUID().uuidString).mp4")
        do { try videoData.write(to: tmp) } catch { return nil }
        defer { try? FileManager.default.removeItem(at: tmp) }

        let asset = AVURLAsset(url: tmp)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)

        guard let cg0 = try? await cgFrame(gen, asset, seconds: 0) else { return nil }
        guard let big = jpegData(cg0, targetWidth: 480),
              let mini = jpegData(cg0, targetWidth: 160) else { return nil }
        return (big, mini)
    }

    private static func cgFrame(_ gen: AVAssetImageGenerator, _ asset: AVURLAsset,
                                seconds: Double) async throws -> CGImage {
        if #available(iOS 16.0, *) {
            let secs = try await asset.load(.duration).seconds
            let t = CMTime(seconds: min(max(seconds, 0), max(secs - 0.1, 0)),
                           preferredTimescale: 600)
            return try await withCheckedThrowingContinuation { cont in
                gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: t)]) { _, cg, _, _, err in
                    if let cg { cont.resume(returning: cg) }
                    else { cont.resume(throwing: err ?? NSError(domain: "MediaKit", code: -1)) }
                }
            }
        } else {
            let t = CMTime(seconds: seconds, preferredTimescale: 600)
            return try await withCheckedThrowingContinuation { cont in
                gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: t)]) { _, cg, _, _, err in
                    if let cg { cont.resume(returning: cg) }
                    else { cont.resume(throwing: err ?? NSError(domain: "MediaKit", code: -1)) }
                }
            }
        }
    }

    private static func jpegData(_ cg: CGImage, targetWidth: CGFloat) -> Data? {
        let ratio = targetWidth / max(CGFloat(cg.width), 1)
        let w = max(Int(targetWidth), 1)
        let h = max(Int(CGFloat(cg.height) * ratio), 1)
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { _ in
            UIImage(cgImage: cg).draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return rendered.jpegData(compressionQuality: 0.8)
    }

    // MARK: - 远端下载（语音/文件：下到 Caches 再处理；同一 URL 复用缓存）

    /// 鉴权口径（M7 修复，对齐安卓 App.newImageLoader/AvatarCache）：
    /// 自家网关 `/im-server/` 的下载地址必须带 `Cookie: _a`（否则 401），
    /// 其他主机**绝不外泄 token**（安卓 withAuth 同语义）。
    static func authHeaders(for url: URL) -> [String: String] {
        guard url.absoluteString.contains("/im-server/"),
              let cred = HttpClient.shared.credentialProvider(), !cred.token.isEmpty else {
            return [:]
        }
        return ["Cookie": "\(Config.authCookieName)=\(cred.token)"]
    }

    private static let mediaSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 300
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    static func cachedRemote(_ url: URL) async throws -> URL {
        let key = abs(url.absoluteString.hashValue)
        let local = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("media_\(key)_\(url.lastPathComponent)")
        if FileManager.default.fileExists(atPath: local.path) { return local }
        var req = URLRequest(url: url)
        for (k, v) in authHeaders(for: url) { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await mediaSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "MediaKit", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "下载失败"])
        }
        try data.write(to: local)
        return local
    }

    // MARK: - 远端图片（M7：AsyncImage 无法带 header，/im-server/ 401 ——
    // 走 cachedRemote 带鉴权下载 + NSCache 内存缓存，Image(uiImage:) 渲染）

    private static let imageCache = NSCache<NSString, UIImage>()

    static func remoteImage(_ urlString: String) async -> UIImage? {
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        if let hit = imageCache.object(forKey: urlString as NSString) { return hit }
        guard let local = try? await cachedRemote(url),
              let img = UIImage(contentsOfFile: local.path) else { return nil }
        imageCache.setObject(img, forKey: urlString as NSString)
        return img
    }

    // MARK: - 语音播放（全局单实例：同一条重击暂停，换条自动切换）

    static let voicePlayer = VoicePlayer()

    final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
        private var player: AVAudioPlayer?
        private(set) var playingUrl: String = ""
        var onStateChange: (() -> Void)?

        var isPlaying: Bool { player?.isPlaying ?? false }

        func toggle(_ url: String) {
            Task {
                if isPlaying && playingUrl == url {
                    player?.pause()
                } else if playingUrl == url, let p = player {
                    p.play()
                } else {
                    do {
                        let local = try await cachedRemote(URL(string: url)!)
                        player?.stop()
                        let p = try AVAudioPlayer(contentsOf: local)
                        p.delegate = self
                        p.play()
                        player = p
                        playingUrl = url
                    } catch {
                        playingUrl = ""
                        player = nil
                    }
                }
                DispatchQueue.main.async { self.onStateChange?() }
            }
        }

        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            playingUrl = ""
            self.player = nil
            DispatchQueue.main.async { self.onStateChange?() }
        }
    }
}

/// AAC 录音（对齐安卓 ChatRecorder：点按开始/点按停止，产出 aac 数据 + 秒数）。
/// iOS 无 ADTS 直出能力，用 AAC/MPEG-4 容器（服务端只存 URL 不转码，双端可播）。
final class VoiceRecorder: NSObject {
    private var recorder: AVAudioRecorder?
    private(set) var lastDurationSec: Int = 0

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default)
        try session.setActive(true)
        let out = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("voice_\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        lastDurationSec = 0
        recorder = try AVAudioRecorder(url: out, settings: settings)
        recorder?.record()
    }

    /// 停止并返回 (数据, 秒数)；时长不足 1s 视为误触返回 nil
    func stop() -> (data: Data, seconds: String)? {
        guard let r = recorder else { return nil }
        let secs = Int(r.currentTime.rounded())
        r.stop()
        recorder = nil
        let url = r.url
        lastDurationSec = secs
        try? AVAudioSession.sharedInstance().setActive(false)
        guard secs >= 1, let d = try? Data(contentsOf: url) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.removeItem(at: url)
        return (d, "\(secs)")
    }
}
