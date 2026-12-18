import XCTest
@testable import NexLink

/// M4 L0：媒体链路（黄金发送帧 image/voice/video/file、multipart 黄金体、
/// 上传信封解析、视频文件分型、REST 富媒体 body 回读）。
/// 黄金值经 run/ios_m4_golden.py 独立复刻验算（2026-12-19，M2 教训方法论）。
final class MediaTests: XCTestCase {

    /// 与 SendTests.outgoingText 同构基底（头部四元组一致，黄金帧共享 header 字节）
    private func outgoing(_ contentType: Int) -> MessageEntity {
        var e = MessageEntity()
        e.sid = ""
        e.contextId = "abc123def456"
        e.conversationId = MsgCodec.p2pConversationId("13900000001", "13900000002")
        e.chatType = Messages.CHAT_P2P
        e.senderId = "13900000001"
        e.senderName = "测试甲"
        e.receiverId = "13900000002"
        e.receiverType = Messages.U_NORMAL
        e.contentType = contentType
        e.sendTime = 1_700_000_000_000
        e.direction = 1
        e.status = MsgStatus.SENDING
        return e
    }

    private func hex(_ d: Data) -> String {
        d.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 黄金发送帧（header 段与 M3 text 黄金帧逐字节一致，只有 chats 尾段不同）

    func testGoldenImageFrame() {
        var e = outgoing(Messages.T_IMAGE)
        e.mediaUrl = "https://oss.example.com/a.jpg"
        e.mediaName = "a.jpg"
        e.mediaSize = "1024"
        e.thumbUrl = e.mediaUrl   // sendImage 同语义：thumb = 原图
        let frame = ChatEngine.buildFrame(e, messageId: "mid-1")
        let h = hex(Messages.encodeProtoMsg(frame))
        XCTAssertEqual(h,
            "12560a056d69642d31121a0801120b31333930303030303030311a09e6b58be8af95e794b2"
          + "1a1c0801120b31333930303030303030321a0b3133393030303030303032220c61626331323364656634353638"
          + "80d095ffbc311a320a305001622c0a1d68747470733a2f2f6f73732e6578616d706c652e636f6d2f612e6a7067"
          + "2205612e6a70672a0431303234")
    }

    func testGoldenVoiceFrame() {
        var e = outgoing(Messages.T_VOICE)
        e.mediaUrl = "https://oss.example.com/v.aac"
        e.duration = "6"
        e.mediaSize = "2048"
        let frame = ChatEngine.buildFrame(e, messageId: "mid-1")
        let h = hex(Messages.encodeProtoMsg(frame))
        XCTAssertEqual(h,
            "12560a056d69642d31121a0801120b31333930303030303030311a09e6b58be8af95e794b2"
          + "1a1c0801120b31333930303030303030321a0b3133393030303030303032220c61626331323364656634353638"
          + "80d095ffbc311a2e0a2c50026a280a1d68747470733a2f2f6f73732e6578616d706c652e636f6d2f762e616163"
          + "1201361a0432303438")
    }

    func testGoldenVideoFrame() {
        var e = outgoing(Messages.T_VIDEO)
        e.mediaUrl = "https://oss.example.com/v.mp4"
        e.thumbUrl = "https://oss.example.com/big.jpg"
        e.mediaName = "v.mp4"
        e.mediaSize = "999999"
        e.miniThumbUrl = "https://oss.example.com/mini.jpg"
        let frame = ChatEngine.buildFrame(e, messageId: "mid-1")
        let h = hex(Messages.encodeProtoMsg(frame))
        // 双遮罩契约：field5 jsonParam = {"miniThumbUrl":"..."}（无空格紧凑 JSON）
        XCTAssertEqual(h,
            "12560a056d69642d31121a0801120b31333930303030303030311a09e6b58be8af95e794b2"
          + "1a1c0801120b31333930303030303030321a0b3133393030303030303032220c61626331323364656634353638"
          + "80d095ffbc311a8c010a890150037284010a1d68747470733a2f2f6f73732e6578616d706c652e636f6d2f762e"
          + "6d7034121f68747470733a2f2f6f73732e6578616d706c652e636f6d2f6269672e6a70671a05762e6d70342206"
          + "3939393939392a337b226d696e695468756d6255726c223a2268747470733a2f2f6f73732e6578616d706c652e"
          + "636f6d2f6d696e692e6a7067227d")
    }

    /// miniThumb 为空时 jsonParam 不落线（对齐安卓 str 跳空）
    func testGoldenVideoFrameNoMini() {
        var e = outgoing(Messages.T_VIDEO)
        e.mediaUrl = "https://oss.example.com/v.mp4"
        e.thumbUrl = "https://oss.example.com/big.jpg"
        e.mediaName = "v.mp4"
        e.mediaSize = "999999"
        let frame = ChatEngine.buildFrame(e, messageId: "mid-1")
        let h = hex(Messages.encodeProtoMsg(frame))
        XCTAssertEqual(h,
            "12560a056d69642d31121a0801120b31333930303030303030311a09e6b58be8af95e794b2"
          + "1a1c0801120b31333930303030303030321a0b3133393030303030303032220c61626331323364656634353638"
          + "80d095ffbc311a550a535003724f0a1d68747470733a2f2f6f73732e6578616d706c652e636f6d2f762e6d7034"
          + "121f68747470733a2f2f6f73732e6578616d706c652e636f6d2f6269672e6a70671a05762e6d70342206393939"
          + "393939")
    }

    func testGoldenFileFrame() {
        var e = outgoing(Messages.T_FILE)
        e.mediaUrl = "https://oss.example.com/f.pdf"
        e.mediaName = "合同.pdf"
        e.mediaSize = "40960"
        let frame = ChatEngine.buildFrame(e, messageId: "mid-1")
        let h = hex(Messages.encodeProtoMsg(frame))
        XCTAssertEqual(h,
            "12560a056d69642d31121a0801120b31333930303030303030311a09e6b58be8af95e794b2"
          + "1a1c0801120b31333930303030303030321a0b3133393030303030303032220c61626331323364656634353638"
          + "80d095ffbc311a380a3650047a320a1d68747470733a2f2f6f73732e6578616d706c652e636f6d2f662e706466"
          + "120ae59088e5908c2e7064661a053430393630")
    }

    // MARK: - multipart 黄金体（Multipart.body 锁格式；Spring @RequestParam 语义兼容）

    func testMultipartGolden() {
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("fake".utf8)
        let body = Multipart.body(boundary: "B0undary", field: "file",
                                  filename: "img.jpg", mime: "image/jpeg", data: data)
        XCTAssertEqual(hex(body),
            "2d2d4230756e646172790d0a436f6e74656e742d446973706f736974696f6e3a20666f726d2d64617461"
          + "3b206e616d653d2266696c65223b2066696c656e616d653d22696d672e6a7067220d0a"
          + "436f6e74656e742d547970653a20696d6167652f6a7065670d0a0d0a"
          + "89504e470d0a1a0a66616b65"
          + "0d0a2d2d4230756e646172792d2d0d0a")
        XCTAssertEqual(Multipart.contentType("B0undary"), "multipart/form-data; boundary=B0undary")
    }

    // MARK: - 上传信封解析（不打网络）

    func testParseUpload() throws {
        let env = #"{"code":"00000","message":"成功","body":{"url":"https://oss.example.com/x.jpg"}}"#
        let url = try MsgApi.parseUpload(Data(env.utf8))
        XCTAssertEqual(url, "https://oss.example.com/x.jpg")
    }

    func testParseUploadBizError() {
        let env = #"{"code":"10001","message":"未登录"}"#
        XCTAssertThrowsError(try MsgApi.parseUpload(Data(env.utf8)))
    }

    // MARK: - 视频文件分型（对齐安卓 isVideoFile：文件入口选到视频自动改发视频）

    func testIsVideoFile() {
        XCTAssertTrue(ChatEngine.isVideoFile("movie.mp4"))
        XCTAssertTrue(ChatEngine.isVideoFile("clip.MOV"))
        XCTAssertTrue(ChatEngine.isVideoFile("a.webm"))
        XCTAssertFalse(ChatEngine.isVideoFile("report.pdf"))
        XCTAssertFalse(ChatEngine.isVideoFile("photo.png"))
        XCTAssertFalse(ChatEngine.isVideoFile("noext"))
    }

    // MARK: - REST 富媒体 body 回读（b64 proto 编码 → decodeContent 回读一致）

    func testRestSendBodyImageRoundTrip() throws {
        var e = outgoing(Messages.T_IMAGE)
        e.mediaUrl = "https://oss.example.com/a.jpg"
        e.mediaName = "a.jpg"
        e.mediaSize = "1024"
        e.thumbUrl = e.mediaUrl
        let body = MsgApi.restSendBody(e)
        XCTAssertEqual(body["contentType"] as? Int, Messages.T_IMAGE)
        let b64 = try XCTUnwrap(body["imageContent"] as? String)
        let w = try XCTUnwrap(Messages.decodeContentImage(b64))
        XCTAssertEqual(w.imageUrl, "https://oss.example.com/a.jpg")
        XCTAssertEqual(w.imageName, "a.jpg")
        XCTAssertEqual(w.imageSize, "1024")
    }

    func testRestSendBodyVideoRoundTrip() throws {
        var e = outgoing(Messages.T_VIDEO)
        e.mediaUrl = "https://oss.example.com/v.mp4"
        e.thumbUrl = "https://oss.example.com/big.jpg"
        e.mediaName = "v.mp4"
        e.mediaSize = "999999"
        e.miniThumbUrl = "https://oss.example.com/mini.jpg"
        let body = MsgApi.restSendBody(e)
        let b64 = try XCTUnwrap(body["videoContent"] as? String)
        let w = try XCTUnwrap(Messages.decodeContentVideo(b64))
        XCTAssertEqual(w.videoUrl, "https://oss.example.com/v.mp4")
        XCTAssertEqual(w.thumbUrl, "https://oss.example.com/big.jpg")
        // jsonParam 承载移动端小图，接收端 parseVideoMiniThumb 还原
        XCTAssertEqual(MsgCodec.parseVideoMiniThumb(w.jsonParam), "https://oss.example.com/mini.jpg")
    }
}
