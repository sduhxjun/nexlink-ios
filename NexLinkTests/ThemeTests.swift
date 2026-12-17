import XCTest
@testable import NexLink

/// M0 单测：主题 token 与安卓 ui/theme/Theme.kt 逐值一致性。
/// L0 层基线：改安卓主题色 → 本组测试必须同步改（一致性裁决：安卓为规格）。
final class ThemeTests: XCTestCase {

    func testBrandColors() {
        XCTAssertEqual(UIColor(NexColors.brand), UIColor(hex: 0x0F6B6B))
        XCTAssertEqual(UIColor(NexColors.brandDeep), UIColor(hex: 0x0A5050))
        XCTAssertEqual(UIColor(NexColors.brandTint), UIColor(hex: 0xE3F4EA))
        XCTAssertEqual(UIColor(NexColors.accent), UIColor(hex: 0x42C770))
        XCTAssertEqual(UIColor(NexColors.btnOnWhite), UIColor(hex: 0x0F7A55))
    }

    func testSurfaceColors() {
        XCTAssertEqual(UIColor(NexColors.listBg), UIColor(hex: 0xF8F6F0))
        XCTAssertEqual(UIColor(NexColors.chatBg), UIColor(hex: 0xFCFCFC))
        XCTAssertEqual(UIColor(NexColors.loginBg), UIColor(hex: 0xF2F0E9))
        XCTAssertEqual(UIColor(NexColors.card), UIColor(hex: 0xFFFFFF))
        XCTAssertEqual(UIColor(NexColors.card2), UIColor(hex: 0xF5F4F0))
        XCTAssertEqual(UIColor(NexColors.press), UIColor(hex: 0xECEAE2))
    }

    func testBubbleColors() {
        // PC 12-03 拍板：我方浅绿黑字；对方 #E0E0E0 + #D2D2D2 描边
        XCTAssertEqual(UIColor(NexColors.bubbleMine), UIColor(hex: 0x9DF29F))
        XCTAssertEqual(UIColor(NexColors.bubblePeer), UIColor(hex: 0xE0E0E0))
        XCTAssertEqual(UIColor(NexColors.bubblePeerLine), UIColor(hex: 0xD2D2D2))
    }

    func testSemanticColors() {
        XCTAssertEqual(UIColor(NexColors.unread), UIColor(hex: 0xE5484D))
        XCTAssertEqual(UIColor(NexColors.danger), UIColor(hex: 0xB42318))
        XCTAssertEqual(UIColor(NexColors.tick), UIColor(hex: 0x53BDEB))
        XCTAssertEqual(UIColor(NexColors.pin), UIColor(hex: 0xC8A24A))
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

extension UIColor {
    convenience init(hex: UInt32, alpha: UInt32 = 0xFF) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: CGFloat(alpha) / 255)
    }
}
