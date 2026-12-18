import SwiftUI

/// 通话页（M5）：全屏覆盖，对齐安卓 CallScreen 的三态布局。
/// 音频-only（M5 不做视频渲染；video 类型仅文案提示）。
struct CallView: View {
    @ObservedObject var cm = CallManager.shared

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
                callTypeBadge
                Text(cm.ui.peerName.isEmpty ? cm.ui.peerId : cm.ui.peerName)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.top, 16)
                statusText
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.top, 8)
                Spacer()
                controls
                    .padding(.bottom, 48)
            }
        }
    }

    private var callTypeBadge: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 96, height: 96)
            Image(systemName: cm.ui.callType == "video" ? "video.fill" : "phone.fill")
                .font(.system(size: 34))
                .foregroundColor(.white)
        }
    }

    @ViewBuilder
    private var statusText: some View {
        if cm.ui.phase == .inCall && cm.ui.peerJoined {
            Text(fmt(cm.ui.durationSec))
        } else {
            Text(cm.ui.hint)
        }
    }

    // MARK: - 控制区（三态）

    @ViewBuilder
    private var controls: some View {
        switch cm.ui.phase {
        case .ringing:
            // 被叫：拒绝 / 接听
            HStack(spacing: 72) {
                controlButton("phone.down.fill", "拒绝", color: Color.red) { cm.reject() }
                controlButton("phone.fill", "接听", color: Color.green) { cm.accept() }
            }
        case .callingOut:
            // 主叫呼叫中：取消
            controlButton("phone.down.fill", "取消", color: Color.red) { cm.hangUp() }
        case .inCall:
            // 通话中：静音 / 挂断
            HStack(spacing: 72) {
                controlButton(cm.ui.muted ? "mic.slash.fill" : "mic.fill",
                              cm.ui.muted ? "已静音" : "静音",
                              color: Color.white.opacity(0.85), bg: Color.white.opacity(0.15)) {
                    cm.toggleMute()
                }
                controlButton("phone.down.fill", "挂断", color: Color.red) { cm.hangUp() }
            }
        case .idle:
            EmptyView()
        }
    }

    private func controlButton(_ icon: String, _ label: String,
                               color: Color, bg: Color = Color.white.opacity(0.12),
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 22))
                    .foregroundColor(color)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(bg))
                Text(label)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.7))
            }
        }
        .buttonStyle(.plain)
    }

    private func fmt(_ secs: Int64) -> String {
        String(format: "%02ld:%02ld", secs / 60, secs % 60)
    }
}
