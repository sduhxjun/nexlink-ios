import XCTest
@testable import NexLink

/// M7 L0 补缺：三套时间口径黄金（IOS-TIME-01）+ status-sync 单调升级规则（IOS-STS-01~04）
/// + 客户端环境断言（IOS-AUTH-04）。
/// 黄金值时区锁 Asia/Shanghai + 固定 now，任何 runner 上稳定。
final class RegressionTests: XCTestCase {

    // 固定「现在」= 2026-12-19（周六）18:30 Asia/Shanghai（UTC+8 → UTC 10:30）
    private let now: Int64 = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c.date(from: DateComponents(year: 2026, month: 12, day: 19,
                                           hour: 18, minute: 30, second: 0))!
            .timeIntervalSince1970 milliseconds
    }()

    /// 在 Asia/Shanghai 下构造固定时刻
    private func ts(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c.date(from: DateComponents(year: year, month: month, day: day,
                                           hour: hour, minute: minute, second: 0))!
            .timeIntervalSince1970 milliseconds
    }

    override func setUp() {
        super.setUp()
        TimeFmt.testTimeZone = TimeZone(identifier: "Asia/Shanghai")
        TimeFmt.testNow = now
    }

    override func tearDown() {
        TimeFmt.testTimeZone = nil
        TimeFmt.testNow = nil
        super.tearDown()
    }

    // MARK: - IOS-TIME-01 三口径

    func testConvListTime() {
        // 今天 → HH:mm
        XCTAssertEqual(TimeFmt.convListTime(ts(2026, 12, 19, 9, 5)), "09:05")
        // 昨天 → 固定文案
        XCTAssertEqual(TimeFmt.convListTime(ts(2026, 12, 18, 23, 59)), "昨天")
        // 7 天内 → 英文星期缩写（en_US，PC Qt ddd 同口径；12-16 = 周三 → Wed）
        XCTAssertEqual(TimeFmt.convListTime(ts(2026, 12, 16, 12, 0)), "Wed")
        XCTAssertEqual(TimeFmt.convListTime(ts(2026, 12, 14, 12, 0)), "Mon")
        // 更早 → yyyy/MM/dd
        XCTAssertEqual(TimeFmt.convListTime(ts(2026, 12, 11, 12, 0)), "2026/12/11")
        // 跨年
        XCTAssertEqual(TimeFmt.convListTime(ts(2025, 6, 1, 10, 0)), "2025/06/01")
        // 空
        XCTAssertEqual(TimeFmt.convListTime(0), "")
    }

    func testFavoriteTime() {
        XCTAssertEqual(TimeFmt.favoriteTime(ts(2026, 12, 19, 8, 1)), "今天 08:01")
        XCTAssertEqual(TimeFmt.favoriteTime(ts(2026, 12, 18, 22, 10)), "昨天 22:10")
        // 本年（非今天昨天）
        XCTAssertEqual(TimeFmt.favoriteTime(ts(2026, 12, 10, 7, 30)), "12-10 07:30")
        // 跨年
        XCTAssertEqual(TimeFmt.favoriteTime(ts(2025, 6, 1, 10, 0)), "2025-06-01 10:00")
        XCTAssertEqual(TimeFmt.favoriteTime(0), "")
    }

    func testBubbleTime() {
        XCTAssertEqual(TimeFmt.bubbleTime(ts(2026, 12, 19, 18, 30)), "18:30")
        // 本年非今天（注意：气泡口径**没有**昨天分支，昨天也走 MM-dd HH:mm）
        XCTAssertEqual(TimeFmt.bubbleTime(ts(2026, 12, 18, 23, 59)), "12-18 23:59")
        // 跨年
        XCTAssertEqual(TimeFmt.bubbleTime(ts(2025, 6, 1, 10, 0)), "2025-06-01 10:00")
        XCTAssertEqual(TimeFmt.bubbleTime(0), "")
        XCTAssertEqual(TimeFmt.sectionLabel(ts(2026, 12, 10, 7, 30)), "12-10 07:30")
    }

    func testDayDiff() {
        // 同日 0、跨日 1、负方向
        XCTAssertEqual(TimeFmt.dayDiff(ts(2026, 12, 19, 10, 0), ts(2026, 12, 19, 23, 0)), 0)
        XCTAssertEqual(TimeFmt.dayDiff(ts(2026, 12, 18, 23, 59), ts(2026, 12, 19, 0, 1)), 1)
        XCTAssertEqual(TimeFmt.dayDiff(ts(2026, 12, 19, 0, 1), ts(2026, 12, 18, 23, 59)), -1)
        // 跨月/跨年
        XCTAssertEqual(TimeFmt.dayDiff(ts(2026, 11, 30, 12, 0), ts(2026, 12, 2, 12, 0)), 2)
        XCTAssertEqual(TimeFmt.dayDiff(ts(2025, 12, 31, 12, 0), ts(2026, 1, 1, 12, 0)), 1)
        // 未来（列表口径不会出现，但函数语义要对）
        XCTAssertEqual(TimeFmt.dayDiff(ts(2026, 12, 21, 12, 0), ts(2026, 12, 19, 12, 0)), -2)
    }

    // MARK: - IOS-STS-01~04 单调升级规则

    func testStatusPriority() {
        // 优先级：撤回 > 删除 > 已读
        XCTAssertEqual(StatusRules.upgradedStatus(withdraw: true, delete: true, read: true,
                                                  current: MsgStatus.SENT), MsgStatus.WITHDRAWN)
        XCTAssertEqual(StatusRules.upgradedStatus(withdraw: false, delete: true, read: true,
                                                  current: MsgStatus.SENT), MsgStatus.DELETED)
        XCTAssertEqual(StatusRules.upgradedStatus(withdraw: false, delete: false, read: true,
                                                  current: MsgStatus.SENT), MsgStatus.READ)
        // 无标志 → nil
        XCTAssertNil(StatusRules.upgradedStatus(withdraw: false, delete: false, read: false,
                                                current: MsgStatus.SENT))
    }

    func testStatusMonotonic() {
        // IOS-STS-02：只升不降——已读的消息收到 read 行不重放；删除/撤回的收到 read 不回退
        XCTAssertNil(StatusRules.upgradedStatus(withdraw: false, delete: false, read: true,
                                                current: MsgStatus.READ))
        XCTAssertNil(StatusRules.upgradedStatus(withdraw: false, delete: false, read: true,
                                                current: MsgStatus.WITHDRAWN))
        XCTAssertNil(StatusRules.upgradedStatus(withdraw: false, delete: false, read: true,
                                                current: MsgStatus.DELETED))
        // 同状态不重放
        XCTAssertNil(StatusRules.upgradedStatus(withdraw: false, delete: false, read: true,
                                                current: MsgStatus.READ))
        // 撤回（4）> 删除（3）> 已读（2）> 发送（1）——数值阶梯支撑单调规则
        XCTAssertLessThan(MsgStatus.SENT, MsgStatus.READ)
        XCTAssertLessThan(MsgStatus.READ, MsgStatus.DELETED)
        XCTAssertLessThan(MsgStatus.DELETED, MsgStatus.WITHDRAWN)
    }

    func testReducesUnread() {
        // IOS-STS-01/04：接收+SENT→READ 才回减；自己发的（direction=1）不回减；重放不回减
        XCTAssertTrue(StatusRules.reducesUnread(newStatus: MsgStatus.READ, oldStatus: MsgStatus.SENT, direction: 0))
        XCTAssertFalse(StatusRules.reducesUnread(newStatus: MsgStatus.READ, oldStatus: MsgStatus.SENT, direction: 1))
        XCTAssertFalse(StatusRules.reducesUnread(newStatus: MsgStatus.WITHDRAWN, oldStatus: MsgStatus.SENT, direction: 0))
        XCTAssertFalse(StatusRules.reducesUnread(newStatus: MsgStatus.READ, oldStatus: MsgStatus.READ, direction: 0))
    }

    // MARK: - IOS-AUTH-04 客户端环境断言

    func testClientEnvironmentContract() {
        // 多端互踢按 appId:clientType 精确投递：iOS 必须固定 MOBILE
        XCTAssertEqual(Config.clientType, "MOBILE")
        // 鉴权走 Cookie _a（勿 Bearer，与 PC/安卓同口径）
        XCTAssertEqual(Config.authCookieName, "_a")
        XCTAssertEqual(Config.appId, "imchat")
        // WS 握手 wss
        XCTAssertTrue(Config.wsUrl.hasPrefix("wss://"))
        // mcp 基址（M6）
        XCTAssertEqual(Config.mcpBase, "https://sumik.com.cn/im-mcp")
    }
}

private extension Double {
    /// 秒（Date.timeIntervalSince1970）→ 毫秒
    var milliseconds: Int64 { Int64(self * 1000) }
}
