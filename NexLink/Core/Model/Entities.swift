import Foundation

// 本地数据模型（逐字段对齐安卓 `db/Entities.kt`——两表 schema 一致才能跨端行为一致）。

/// 消息状态（对齐 pc-client MessageStatus）
enum MsgStatus {
    static let SENDING = 0
    static let SENT = 1      // UN_READ：发送方向终态（服务端不回对方已读）
    static let READ = 2
    static let DELETED = 3
    static let WITHDRAWN = 4
    static let SEND_FAILED = 5
}

enum ConvType {
    static let P2P = 0
    static let GROUP = 1
    static let FORUM = 2
}

struct MessageEntity: Equatable {
    var mid: Int64 = 0               // SQLite rowid
    var sid: String = ""
    var contextId: String = ""
    var conversationId: String = ""
    var topicId: String = ""
    var chatType: Int = Messages.CHAT_P2P
    var senderId: String = ""
    var senderName: String = ""
    var senderType: Int = 1
    var receiverId: String = ""
    var receiverType: Int = 1
    var contentType: Int = Messages.T_TEXT
    var text: String = ""
    var atUsers: String = ""         // JSON 数组字符串
    var mediaUrl: String = ""
    var mediaName: String = ""
    var mediaSize: String = ""
    var duration: String = ""
    var thumbUrl: String = ""
    var miniThumbUrl: String = ""    // 视频双遮罩：移动端小遮罩（thumbUrl 为 PC 大遮罩）
    var faceName: String = ""
    var faceUrl: String = ""
    var lat: String = ""
    var lng: String = ""
    var locTitle: String = ""
    var locDesc: String = ""
    var citeMessageId: String = ""
    var citeContent: String = ""     // JSON 快照 {senderName,contentType,summary,...}
    var mergeJson: String = ""       // 合并转发快照 JSON
    var jsonContent: String = ""     // 系统消息 SysMsgContent 等原文
    var sequence: Int64 = 0
    var userSeq: Int64 = 0
    var sendTime: Int64 = 0
    var status: Int = MsgStatus.SENDING
    var direction: Int = 0           // 0 收 / 1 发
}

struct ConversationEntity: Hashable {
    var sessionId: String            // 主键
    var type: Int = ConvType.P2P
    var peerId: String = ""
    var peerName: String = ""
    var avatar: String = ""
    var lastMsgTime: Int64 = 0
    var lastMsgSummary: String = ""
    var unreadCount: Int = 0
    var isPinned: Bool = false
    var isDoNotDisturb: Bool = false
    var draftMsg: String = ""
    var maxSeq: Int64 = 0            // 本地已知会话最大 seq（群/社区读扩散增量拉取用）
    var updatedAt: Int64 = 0
}

struct UserEntity {
    var openId: String               // 主键
    var name: String = ""
    var avatar: String = ""
    var phone: String = ""
    var mail: String = ""
    var description: String = ""
    var remark: String = ""
    var status: Int = 0
    var isFriend: Bool = false
}
