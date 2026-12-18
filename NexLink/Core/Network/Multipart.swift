import Foundation

/// multipart/form-data 组装（M4，对齐安卓 OkHttp MultipartBody.FORM 的语义契约：
/// 服务端 Spring `@RequestParam MultipartFile file` 只按标准 multipart 解析，
/// 不要求与 OkHttp 逐字节一致——这里用最简标准格式，L0 黄金测试锁字节）。
enum Multipart {

    static func contentType(_ boundary: String) -> String {
        "multipart/form-data; boundary=\(boundary)"
    }

    /// 标准单 part body：
    /// --boundary\r\n Content-Disposition: form-data; name="file"; filename="x"\r\n
    /// Content-Type: mime\r\n \r\n <bytes> \r\n --boundary--\r\n
    static func body(boundary: String, field: String, filename: String,
                     mime: String, data: Data) -> Data {
        var out = Data()
        out.append(Data("--\(boundary)\r\n".utf8))
        out.append(Data("Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(filename)\"\r\n".utf8))
        out.append(Data("Content-Type: \(mime)\r\n".utf8))
        out.append(Data("\r\n".utf8))
        out.append(data)
        out.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return out
    }
}
