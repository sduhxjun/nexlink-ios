import SwiftUI

// 设计 token 移植自安卓 `ui/theme/Theme.kt`（2026-12-07 v3，色值以 PC 端现行代码为准）。
// ⚠️ 与安卓逐值对齐，改任何一个色值必须两端同步（一致性裁决：安卓为规格）。
// 不做深色主题：PC/安卓均无，iOS 单独做即无依据的第二套设计。

enum NexColors {
    // ---- 品牌 ----
    static let brand      = Color(hex: 0x0F6B6B)  // 主色：顶栏/选中/主按钮
    static let brandDeep  = Color(hex: 0x0A5050)  // 按下态
    static let brandTint  = Color(hex: 0xE3F4EA)  // 图标底/选中背景
    static let accent     = Color(hex: 0x42C770)  // 在线小圆点
    static let btnOnWhite = Color(hex: 0x0F7A55)  // 白底按钮专用

    // ---- 表面 ----
    static let listBg     = Color(hex: 0xF8F6F0)  // 列表页底
    static let chatBg     = Color(hex: 0xFCFCFC)  // 聊天区底
    static let appCenterBg = Color(hex: 0xFAFAFA)
    static let loginBg    = Color(hex: 0xF2F0E9)  // 登录页底
    static let card       = Color(hex: 0xFFFFFF)
    static let card2      = Color(hex: 0xF5F4F0)
    static let press      = Color(hex: 0xECEAE2)  // 按压态

    // ---- 线条 ----
    static let lineList   = Color(hex: 0xE5E2DB)
    static let lineChat   = Color(hex: 0xE5E5E5)
    static let stroke     = Color(hex: 0x000000, alpha: 0x1A)

    // ---- 文字 ----
    static let name       = Color(hex: 0x000000)
    static let text       = Color(hex: 0x1F2328)
    static let subRow     = Color(hex: 0x555555)
    static let sub        = Color(hex: 0x6B7280)
    static let placeholder = Color(hex: 0x929AA5)
    static let disabled   = Color(hex: 0xB9BDC4)
    static let onBrand    = Color.white

    // ---- 气泡 ----
    static let bubbleMine = Color(hex: 0x9DF29F)
    static let bubbleMineText = Color(hex: 0x000000)
    static let bubblePeer = Color(hex: 0xE0E0E0)
    static let bubblePeerLine = Color(hex: 0xD2D2D2)
    static let bubblePeerText = Color(hex: 0x1F2328)

    // ---- 语义 ----
    static let unread     = Color(hex: 0xE5484D)
    static let mute       = Color(hex: 0xB9BDC4)
    static let muteIcon   = Color(hex: 0x8A9099)
    static let success    = Color(hex: 0x0A6B48)
    static let danger     = Color(hex: 0xB42318)
    static let warning    = Color(hex: 0xB54708)   // 离线横幅等警示（M1 新增）
    static let tick       = Color(hex: 0x53BDEB)
    static let pin        = Color(hex: 0xC8A24A)

    // ---- 应用中心图标底色 ----
    static let appTeal    = Color(hex: 0x0F6B6B)
    static let appBlue    = Color(hex: 0x4F7C9B)
    static let appAmber   = Color(hex: 0xDDA03A)
    static let appViolet  = Color(hex: 0x7E79A8)
    static let chipBg     = Color(hex: 0xEFEDE8)

    // ---- 文件气泡徽标（对齐安卓 2026-12-17 微信样式配色）----
    static let fileW      = Color(hex: 0x3A7BEF)   // Word 蓝
    static let fileX      = Color(hex: 0x21A566)   // Excel 绿
    static let fileP      = Color(hex: 0xED6C36)   // PPT 橙
    static let filePdf    = Color(hex: 0xE9443B)   // PDF 红
    static let fileTxt    = Color(hex: 0x7E8C9C)   // TXT/其他 灰
    static let fileCsv    = Color(hex: 0x5BA854)   // CSV 绿

    // ---- 文字色（M2 补齐，对齐安卓 Theme.kt：Name/Text/Sub/Placeholder）----
    static let textPrimary   = Color(hex: 0x000000)   // Name：会话名/联系人名
    static let textBody      = Color(hex: 0x1F2328)   // Text：正文
    static let textSubRow    = Color(hex: 0x555555)   // SubRow
    static let textSecondary = Color(hex: 0x6B7280)   // Sub：消息预览/时间
    static let textHint      = Color(hex: 0x929AA5)   // Placeholder
    static let textDisabled  = Color(hex: 0xB9BDC4)   // Disabled / Mute（免打扰角标灰）
}

/// 6 级字号（最小 11pt），对齐安卓 NexType。
enum NexType {
    static let h1      = NexFont(20, .semibold, 28)
    static let title   = NexFont(17, .semibold, 24)
    static let body    = NexFont(16, .medium, 22)      // 会话名/联系人名
    static let bodyReg = NexFont(15, .regular, 22)
    static let sub     = NexFont(13, .regular, 18)     // 消息预览/时间
    static let caption = NexFont(12, .regular, 16)
    static let micro   = NexFont(11, .medium, 14)      // 角标，不得小于 11
    static let section = NexFont(16, .semibold, 22)
}

struct NexFont {
    let size: CGFloat
    let weight: Font.Weight
    let lineHeight: CGFloat

    init(_ size: CGFloat, _ weight: Font.Weight, _ lineHeight: CGFloat) {
        self.size = size
        self.weight = weight
        self.lineHeight = lineHeight
    }

    var font: Font { .system(size: size, weight: weight) }
}

/// 圆角语义（pt 对齐安卓 dp），对齐 NexShape。
enum NexShape {
    static let bubble: CGFloat = 12
    static let card: CGFloat = 12
    static let field: CGFloat = 8
    static let button: CGFloat = 8
    static let dialog: CGFloat = 16
    static let appIcon: CGFloat = 14
    static let chip: CGFloat = 15
    static let tag: CGFloat = 6
}

extension Color {
    /// 0xRRGGBB（可选 0xAARRGGBB）→ Color，避免逐个改 asset catalog
    init(hex: UInt32, alpha: UInt32 = 0xFF) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: Double(alpha) / 255)
    }
}
