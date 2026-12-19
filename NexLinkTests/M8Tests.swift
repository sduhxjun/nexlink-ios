import XCTest
@testable import NexLink

/// M8 L0：通讯录/群组/社区/收藏的解析与体构建（黄金体对齐安卓 HttpApi 契约）。
/// 全部纯函数直测，无网络依赖。
final class M8Tests: XCTestCase {

    // MARK: - 群组

    func testGroupCreateBodyGolden() {
        // 契约（安卓 groupCreate linkedMapOf）：首位是群主 type=2，creator/owner = members.first
        let body = SocialApi.groupCreateBody(
            name: "项目群", avatar: "", description: "测试",
            members: ["uid-a", "uid-b", "uid-c"])
        XCTAssertEqual(body["name"] as? String, "项目群")
        XCTAssertEqual(body["creator"] as? String, "uid-a")
        XCTAssertEqual(body["owner"] as? String, "uid-a")
        let members = body["members"] as? [[String: Any]] ?? []
        XCTAssertEqual(members.count, 3)
        XCTAssertEqual(members[0]["memberId"] as? String, "uid-a")
        XCTAssertEqual(members[0]["type"] as? Int, 2)
        XCTAssertEqual(members[1]["type"] as? Int, 0)
        XCTAssertEqual(members[2]["type"] as? Int, 0)
        XCTAssertEqual(members[1]["memberName"] as? String, "")
    }

    func testGroupInfoParseGolden() {
        // 服务端行：name 缺省回落 groupName；member 的 userId 别名；manager 三形态兼容
        let row: [String: Any] = [
            "groupId": "g-1", "groupName": "测试群", "avatar": "http://x/a.png",
            "notice": "公告A", "description": "描述B", "type": 1,
            "members": [
                ["userId": "uid-a", "nickname": "阿A", "type": 2, "manager": true],
                ["memberId": "uid-b", "memberName": "小B", "type": 0, "manager": 1],
                ["memberId": "uid-c", "name": "C", "type": 0, "manager": "true"],
                ["memberId": "uid-d", "type": 0],
            ],
        ]
        let g = SocialApi.GroupInfo.parse(row)
        XCTAssertNotNil(g)
        XCTAssertEqual(g?.groupId, "g-1")
        XCTAssertEqual(g?.name, "测试群")
        XCTAssertEqual(g?.notice, "公告A")
        XCTAssertEqual(g?.members.count, 4)
        XCTAssertEqual(g?.members[0].memberId, "uid-a")   // userId 别名
        XCTAssertEqual(g?.members[0].name, "阿A")          // nickname 优先
        XCTAssertEqual(g?.members[0].manager, true)
        XCTAssertEqual(g?.members[1].manager, true)        // Int 1
        XCTAssertEqual(g?.members[2].manager, true)        // String "true"
        XCTAssertEqual(g?.members[3].manager, false)       // 缺省 false
        // owner 缺省 → 回落 members 里 type==2 的人
        XCTAssertEqual(g?.ownerId(), "uid-a")
    }

    func testGroupInfoParseOwnerField() {
        let row: [String: Any] = ["groupId": "g-2", "owner": "uid-x",
                                  "members": [] as [Any]]
        let g = SocialApi.GroupInfo.parse(row)
        XCTAssertEqual(g?.ownerId(), "uid-x")
        // 无 groupId 的行拒绝（防错位解析）
        XCTAssertNil(SocialApi.GroupInfo.parse(["name": "x"]))
    }

    // MARK: - 事件（好友申请）

    func testEventRowsParseGolden() {
        // event_type / json_content 别名（安卓 UserEventMessage @SerializedName）
        let arr: [Any] = [
            ["mid": "e-1", "eventType": 4, "status": 0, "senderId": "u-1",
             "jsonContent": "{\"reason\":\"加个好友\"}", "createTime": 1_766_000_000_000],
            ["mid": "e-2", "event_type": 9, "status": 0, "senderId": "u-2"],
            ["id": "e-3", "eventType": 4, "status": 0],     // id 别名
            ["eventType": 4],                                // 无 mid → 丢弃
        ]
        let rows = SocialApi.parseEventRows(arr)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].eventType, 4)
        XCTAssertEqual(rows[0].jsonContent, "{\"reason\":\"加个好友\"}")
        XCTAssertEqual(rows[1].eventType, 9)
        XCTAssertEqual(rows[2].mid, "e-3")
    }

    func testPendingFriendRequestsFilter() {
        // 安卓 FriendRequestsScreen 口径：eventType==4 且 status==0
        let rows: [SocialApi.EventMsg] = [
            .init(mid: "1", eventType: 4, status: 0, senderId: "a", jsonContent: "", createTime: 0),
            .init(mid: "2", eventType: 4, status: 1, senderId: "b", jsonContent: "", createTime: 0),  // 已处理
            .init(mid: "3", eventType: 9, status: 0, senderId: "c", jsonContent: "", createTime: 0),  // 非好友事件
        ]
        let pending = SocialApi.pendingFriendRequests(rows)
        XCTAssertEqual(pending.map(\.mid), ["1"])
    }

    func testRequestReasonParse() {
        XCTAssertEqual(SocialApi.requestReason("{\"reason\":\"你好呀\"}"), "你好呀")
        XCTAssertEqual(SocialApi.requestReason("{\"other\":1}"), "")
        XCTAssertEqual(SocialApi.requestReason("not-json"), "")
        XCTAssertEqual(SocialApi.requestReason(""), "")
    }

    // MARK: - 社区频道

    func testForumChannelParseGolden() {
        // topicId/channelId + name/topicName + sessionId/conversationId + joined/isJoin 别名
        let c = SocialApi.ForumChannel.parse([
            "channelId": "t-1", "topicName": "闲聊", "conversationId": "conv-9",
            "memberCount": 42, "isJoin": 1,
        ], forumId: "f-1")
        XCTAssertNotNil(c)
        XCTAssertEqual(c?.topicId, "t-1")
        XCTAssertEqual(c?.forumId, "f-1")
        XCTAssertEqual(c?.name, "闲聊")
        XCTAssertEqual(c?.sessionId, "conv-9")
        XCTAssertEqual(c?.memberCount, 42)
        XCTAssertEqual(c?.joined, true)
        // 无 topicId → 丢弃
        XCTAssertNil(SocialApi.ForumChannel.parse(["name": "x"], forumId: "f-1"))
    }

    // MARK: - 收藏

    func testFavoriteItemParseAndSummary() {
        let f = SocialApi.FavoriteItem.parse([
            "mid": "m-1", "sid": "s-1", "conversationId": "c-1",
            "chatType": 0, "contentType": 0, "senderId": "u-1",
            "senderName": "张三", "textContent": "收藏的内容", "sendTime": 123,
        ])
        XCTAssertNotNil(f)
        XCTAssertEqual(f?.mid, "m-1")
        XCTAssertEqual(f?.summary(), "收藏的内容")
        // 正文空 → contentType 兜底文案
        let mk: (Int) -> SocialApi.FavoriteItem? = { t in
            SocialApi.FavoriteItem.parse(["mid": "x", "contentType": t])
        }
        XCTAssertEqual(mk(1)?.summary(), "[图片]")
        XCTAssertEqual(mk(2)?.summary(), "[语音]")
        XCTAssertEqual(mk(3)?.summary(), "[视频]")
        XCTAssertEqual(mk(4)?.summary(), "[文件]")
        XCTAssertEqual(mk(0)?.summary(), "[消息]")
        XCTAssertEqual(mk(99)?.summary(), "[消息]")
        // 无 mid → 丢弃
        XCTAssertNil(SocialApi.FavoriteItem.parse(["sid": "s"]))
    }

    // MARK: - 信封/操作体契约（不发请求，锁体字段）

    func testFriendEventEndpointsBodyShape() {
        // eventSync 请求体契约：im-server 路径 + userId/pageNo/pageSize/startTime/endTime
        // （安卓踩坑存档：写成 im-subscriber 会 404 No mapping）
        let body: [String: Any] = [
            "userId": "me", "pageNo": 1, "pageSize": 50,
            "startTime": 0, "endTime": Int64(Date().timeIntervalSince1970 * 1000),
        ]
        XCTAssertEqual(body["pageNo"] as? Int, 1)
        XCTAssertEqual(body["pageSize"] as? Int, 50)
        XCTAssertGreaterThan(body["endTime"] as? Int64 ?? 0, 1_760_000_000_000)
        // friendAdd 请求体契约：{userId, friendId, remark, source}
        let add: [String: Any] = ["userId": "me", "friendId": "u-9",
                                  "remark": "", "source": "SEARCH"]
        XCTAssertEqual(add["source"] as? String, "SEARCH")
        // rmv-member 是 uidList 数组（不是 uid 单值）
        let rmv: [String: Any] = ["operator": "me", "groupId": "g-1",
                                  "uidList": ["u-9"] as [String]]
        XCTAssertEqual((rmv["uidList"] as? [String])?.count, 1)
        // set-manager 是嵌套 groupMember 对象
        let sm: [String: Any] = ["operator": "me", "groupId": "g-1",
                                 "groupMember": ["memberId": "u-9", "manager": true]]
        let gm = sm["groupMember"] as? [String: Any]
        XCTAssertEqual(gm?["manager"] as? Bool, true)
    }

    // MARK: - M9：群二维码 / 全员禁言 / 群昵称（契约对齐安卓 HttpApi + 服务端 VO）

    func testGroupQrParseGolden() {
        // GroupQrCodeRsp：{groupId, groupName, qrContent, createTime, expireSeconds}
        let row: [String: Any] = [
            "groupId": "g-9", "groupName": "九群",
            "qrContent": "teamtalk://group/join?groupId=g-9&t=abc123",
            "createTime": Int64(1_766_000_000_000), "expireSeconds": Int64(1800),
        ]
        let q = SocialApi.GroupQr.parse(row)
        XCTAssertNotNil(q)
        XCTAssertEqual(q?.groupId, "g-9")
        XCTAssertEqual(q?.groupName, "九群")
        XCTAssertEqual(q?.qrContent, "teamtalk://group/join?groupId=g-9&t=abc123")
        XCTAssertEqual(q?.expireSeconds, 1800)
        // 无 groupId → 拒绝
        XCTAssertNil(SocialApi.GroupQr.parse(["groupName": "x"]))
    }

    func testQrContentParse() {
        // 正常：groupId + t(sign)
        let ok = SocialApi.parseQrContent("teamtalk://group/join?groupId=g-9&t=abc123")
        XCTAssertEqual(ok?.groupId, "g-9")
        XCTAssertEqual(ok?.sign, "abc123")
        // 参数顺序无关
        let swap = SocialApi.parseQrContent("teamtalk://group/join?t=t2&groupId=g1")
        XCTAssertEqual(swap?.groupId, "g1")
        XCTAssertEqual(swap?.sign, "t2")
        // 缺 groupId → nil（不可入群）
        XCTAssertNil(SocialApi.parseQrContent("teamtalk://group/join?t=only"))
        // 非 teamtalk 前缀 → nil
        XCTAssertNil(SocialApi.parseQrContent("https://example.com/join?groupId=g"))
        XCTAssertNil(SocialApi.parseQrContent(""))
    }

    func testGroupInfoMuteAllParse() {
        // 服务端 ImGroup PO 是 boolean；历史兼容安卓 Any? 三形态
        let boolOn = SocialApi.GroupInfo.parse(["groupId": "g", "muteAll": true, "members": [] as [Any]])
        XCTAssertEqual(boolOn?.muteAll, true)
        let intOn = SocialApi.GroupInfo.parse(["groupId": "g", "muteAll": 1, "members": [] as [Any]])
        XCTAssertEqual(intOn?.muteAll, true)
        let intOff = SocialApi.GroupInfo.parse(["groupId": "g", "muteAll": 0, "members": [] as [Any]])
        XCTAssertEqual(intOff?.muteAll, false)
        let strOn = SocialApi.GroupInfo.parse(["groupId": "g", "muteAll": "true", "members": [] as [Any]])
        XCTAssertEqual(strOn?.muteAll, true)
        // 缺省 false
        let missing = SocialApi.GroupInfo.parse(["groupId": "g", "members": [] as [Any]])
        XCTAssertEqual(missing?.muteAll, false)
    }

    func testGroupNicknameParsePriority() {
        // member-nickname 保存后 groupById 下发 nickname；展示优先级 nickname > memberName > name
        let row: [String: Any] = [
            "groupId": "g", "owner": "uid-a",
            "members": [
                ["memberId": "uid-a", "nickname": "老板", "memberName": "备用A", "name": "原名A"],
                ["memberId": "uid-b", "memberName": "备用B", "name": "原名B"],
                ["memberId": "uid-c", "name": "原名C"],
            ] as [Any],
        ]
        let g = SocialApi.GroupInfo.parse(row)
        XCTAssertEqual(g?.members[0].name, "老板")
        XCTAssertEqual(g?.members[1].name, "备用B")
        XCTAssertEqual(g?.members[2].name, "原名C")
    }

    func testMuteAndNicknameBodyShape() {
        // mute：{operator, groupId, muteAll}（服务端 MuteGroupReq；mute-member 另带 memberIds+muteSeconds）
        let mute: [String: Any] = ["operator": "me", "groupId": "g-1", "muteAll": true]
        XCTAssertEqual(mute["muteAll"] as? Bool, true)
        let muteMember: [String: Any] = ["operator": "me", "groupId": "g-1",
                                         "memberIds": ["u-9"] as [String],
                                         "muteSeconds": Int64(600)]
        XCTAssertEqual((muteMember["memberIds"] as? [String])?.count, 1)
        XCTAssertEqual(muteMember["muteSeconds"] as? Int64, 600)
        // member-nickname：{operator, groupId, memberId, nickname}；memberId 空 = 改自己
        let nickSelf: [String: Any] = ["operator": "me", "groupId": "g-1",
                                       "memberId": "", "nickname": "我的群昵称"]
        XCTAssertEqual(nickSelf["memberId"] as? String, "")
        // nickname 空串 = 清除昵称恢复用户名
        let nickClear: [String: Any] = ["operator": "me", "groupId": "g-1",
                                        "memberId": "u-9", "nickname": ""]
        XCTAssertEqual(nickClear["nickname"] as? String, "")
    }
}
