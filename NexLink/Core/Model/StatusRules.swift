import Foundation

/// status-sync 状态行规则（M7 抽纯函数；逻辑与安卓 `ChatEngine.applyStatusRows` 逐行一致）：
/// - 优先级：撤回 > 删除 > 已读（一行携带多标志时取最高）
/// - **单调升级**：目标状态 ≤ 当前状态则丢弃（旧副本不覆盖新状态）
/// - 红点回减条件：仅「接收方向 + 原状态 SENT（UN_READ）+ 本轮升到 READ」按条数减
enum StatusRules {

    /// 计算状态行的目标状态；nil = 该行无有效标志或会被单调规则拒绝。
    /// `current` 传当前库内状态（-1/无 = 尚无状态）。
    static func upgradedStatus(withdraw: Bool, delete: Bool, read: Bool, current: Int) -> Int? {
        let target: Int
        if withdraw { target = MsgStatus.WITHDRAWN }
        else if delete { target = MsgStatus.DELETED }
        else if read { target = MsgStatus.READ }
        else { return nil }
        guard target > current else { return nil }   // 只升不降
        return target
    }

    /// 本轮升级是否触发红点按条数回减（接收消息被对端已读）
    static func reducesUnread(newStatus: Int, oldStatus: Int, direction: Int) -> Bool {
        newStatus == MsgStatus.READ && oldStatus == MsgStatus.SENT && direction == 0
    }
}
