import XCTest
@testable import NexLink

/// M0 单测：主题 token 与安卓 ui/theme/Theme.kt 逐值一致性。
/// L0 层基线：改安卓主题色 → 本组测试必须同步改（一致性裁决：安卓为规格）。
///
/// 颜色比较必须走分量+精度（assertHex），不能 UIColor 整体 ==：
/// SwiftUI Color(hex:) → UIColor 转换链与 UIColor(red:...) 直构在分量末位
/// 存在 1 ULP 浮点差（CI 实证：0.313726 vs 0.313725），整体相等会假红。
final class ThemeTests: XCTestCase {

    /// 取 UIColor 的 RGBA 分量，与期望 hex 逐通道比较（容差半格 1/510）。
    private func assertHex(_ color: UIColor, _ hex: UInt32, _ name: String,
                           file: StaticString = #filePath, line: UInt = #line) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let tol = 1.0 / 510.0
        XCTAssertEqual(r, CGFloat((hex >> 16) & 0xFF) / 255.0, accuracy: tol, "\(name).r", file: file, line: line)
        XCTAssertEqual(g, CGFloat((hex >> 8) & 0xFF) / 255.0, accuracy: tol, "\(name).g", file: file, line: line)
        XCTAssertEqual(b, CGFloat(hex & 0xFF) / 255.0, accuracy: tol, "\(name).b", file: file, line: line)
        XCTAssertEqual(a, 1.0, accuracy: tol, "\(name).a", file: file, line: line)
    }

    func testBrandColors() {
        assertHex(UIColor(NexColors.brand), 0x0F6B6B, "brand")
        assertHex(UIColor(NexColors.brandDeep), 0x0A5050, "brandDeep")
        assertHex(UIColor(NexColors.brandTint), 0xE3F4EA, "brandTint")
        assertHex(UIColor(NexColors.accent), 0x42C770, "accent")
        assertHex(UIColor(NexColors.btnOnWhite), 0x0F7A55, "btnOnWhite")
    }

    func testSurfaceColors() {
        assertHex(UIColor(NexColors.listBg), 0xF8F6F0, "listBg")
        assertHex(UIColor(NexColors.chatBg), 0xFCFCFC, "chatBg")
        assertHex(UIColor(NexColors.loginBg), 0xF2F0E9, "loginBg")
        assertHex(UIColor(NexColors.card), 0xFFFFFF, "card")
        assertHex(UIColor(NexColors.card2), 0xF5F4F0, "card2")
        assertHex(UIColor(NexColors.press), 0xECEAE2, "press")
    }

    func testBubbleColors() {
        // PC 12-03 拍板：我方浅绿黑字；对方 #E0E0E0 + #D2D2D2 描边
        assertHex(UIColor(NexColors.bubbleMine), 0x9DF29F, "bubbleMine")
        assertHex(UIColor(NexColors.bubblePeer), 0xE0E0E0, "bubblePeer")
        assertHex(UIColor(NexColors.bubblePeerLine), 0xD2D2D2, "bubblePeerLine")
    }

    func testSemanticColors() {
        assertHex(UIColor(NexColors.unread), 0xE5484D, "unread")
        assertHex(UIColor(NexColors.danger), 0xB42318, "danger")
        assertHex(UIColor(NexColors.tick), 0x53BDEB, "tick")
        assertHex(UIColor(NexColors.pin), 0xC8A24A, "pin")
    }

    func testTextColors() {
        // M2 补齐：对齐安卓 Theme.kt Name/Text/SubRow/Sub/Placeholder/Disabled
        assertHex(UIColor(NexColors.textPrimary), 0x000000, "textPrimary")
        assertHex(UIColor(NexColors.textBody), 0x1F2328, "textBody")
        assertHex(UIColor(NexColors.textSubRow), 0x555555, "textSubRow")
        assertHex(UIColor(NexColors.textSecondary), 0x6B7280, "textSecondary")
        assertHex(UIColor(NexColors.textHint), 0x929AA5, "textHint")
        assertHex(UIColor(NexColors.textDisabled), 0xB9BDC4, "textDisabled")
    }

    func testTypeScale() {
        // 6 级字号，最小 11pt（安卓 Micro）
        XCTAssertEqual(NexType.h1.size, 20)
        XCTAssertEqual(NexType.title.size, 17)
        XCTAssertEqual(NexType.body.size, 16)
        XCTAssertEqual(NexType.bodyReg.size, 15)
        XCTAssertEqual(NexType.sub.size, 13)
        XCTAssertEqual(NexType.caption.size, 12)
        XCTAssertEqual(NexType.micro.size, 11)
    }

    func testShapeScale() {
        XCTAssertEqual(NexShape.bubble, 12)
        XCTAssertEqual(NexShape.card, 12)
        XCTAssertEqual(NexShape.field, 8)
        XCTAssertEqual(NexShape.dialog, 16)
    }
}
