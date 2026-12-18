import Foundation

/// 极简 protobuf 编解码（proto2 wire format，仅 varint / length-delimited 两种 wire type）。
/// 逐行移植安卓 `proto/Pb.kt`；字段号与服务端契约一致。
enum Pb {

    // MARK: - Writer

    final class Writer {
        private var buf = Data()

        /// 与 Kotlin ushr（逻辑右移）语义一致：负数按 64 位补码编码为 10 字节 varint
        private func varint(_ v: Int64) {
            var n = UInt64(bitPattern: v)
            while true {
                if n <= 0x7F {                 // 等价 Kotlin「n and 0x7F.inv() == 0L」
                    buf.append(UInt8(n))
                    return
                }
                buf.append(UInt8(truncatingIfNeeded: (n & 0x7F) | 0x80))
                n >>= 7                        // UInt64 逻辑右移
            }
        }

        private func tag(_ field: Int, _ wire: Int) { varint(Int64((field << 3) | wire)) }

        func int64(_ field: Int, _ v: Int64) { if v != 0 { tag(field, 0); varint(v) } }
        func int32(_ field: Int, _ v: Int) { int64(field, Int64(v)) }
        func bool(_ field: Int, _ v: Bool) { int64(field, v ? 1 : 0) }
        func boolAlways(_ field: Int, _ v: Bool) { tag(field, 0); varint(v ? 1 : 0) }

        func bytes(_ field: Int, _ b: Data) { tag(field, 2); varint(Int64(b.count)); buf.append(b) }
        func str(_ field: Int, _ s: String?) {
            if let s, !s.isEmpty { bytes(field, Data(s.utf8)) }
        }
        func strAlways(_ field: Int, _ s: String?) { bytes(field, Data((s ?? "").utf8)) }
        func msg(_ field: Int, _ write: (Writer) -> Void) {
            let w = Writer(); write(w); bytes(field, w.toBytes())
        }

        func toBytes() -> Data { buf }
    }

    // MARK: - Reader

    final class Reader {
        private let data: Data
        private var pos = 0

        init(_ data: Data) { self.data = data }

        var atEnd: Bool { pos >= data.count }

        private mutating func readVarintRaw() -> Int64 {
            var shift: Int64 = 0
            var result: Int64 = 0
            while shift < 64 {
                if pos >= data.count { return result }
                let b = Int64(data[pos]); pos += 1
                result |= (b & 0x7F) << shift
                if b & 0x80 == 0 { return result }
                shift += 7
            }
            return result
        }

        /// 返回 (fieldNo, wireType)；流结束返回 nil。调用后按 wire type 读值。
        mutating func beginField() -> (Int, Int)? {
            while pos < data.count {
                let tag = readVarintRaw()
                return (Int(tag >> 3), Int(tag & 0x7))
            }
            return nil
        }

        mutating func readVarint() -> Int64 { readVarintRaw() }
        mutating func readVarintInt() -> Int { Int(Int32(truncatingIfNeeded: readVarintRaw())) }
        mutating func readBool() -> Bool { readVarintRaw() != 0 }

        mutating func readLen() -> Data {
            let len = Int(readVarintRaw())
            var out = Data()
            if len > 0 && pos + len <= data.count {
                out = data.subdata(in: (data.startIndex + pos)..<(data.startIndex + pos + len))
                pos += len
            } else if len > 0 {
                pos = data.count
            }
            return out
        }

        mutating func readStr() -> String { String(data: readLen(), encoding: .utf8) ?? "" }

        mutating func skip(_ wire: Int) {
            switch wire {
            case 0: _ = readVarintRaw()
            case 1: pos += 8
            case 2: _ = readLen()
            case 5: pos += 4
            default: pos = data.count   // 未知 wire type，终止解析防死循环
            }
            if pos > data.count { pos = data.count }
        }
    }
}
