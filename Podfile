# NexLink iOS CocoaPods（M5 声网 RTC）。
# CI 流程固定为：xcodegen generate → pod install → xcodebuild -workspace NexLink.xcworkspace。
# 版本对齐安卓 io.agora.rtc:voice-sdk:4.6.4（iOS 用 4.6.x 线）。
platform :ios, '16.0'

target 'NexLink' do
  pod 'AgoraRtcEngine_iOS', '~> 4.6.0'

  target 'NexLinkTests' do
    inherit! :search_paths
  end
end
