import CoreFoundation
import Foundation

/// 字符集检测与解码器，用于中文小说常见编码（UTF-8 / UTF-16 / GBK / GB18030 / Big5，支持坏字节容错恢复）
public enum CharsetDetector {
    /// GB18030 编码（向下兼容 GBK 和 GB2312）
    public static let gbkEncoding: String.Encoding = {
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String.Encoding(rawValue: nsEncoding)
    }()

    /// Big5 繁体中文编码
    public static let big5Encoding: String.Encoding = {
        let cfEncoding = CFStringEncoding(CFStringEncodings.big5.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String.Encoding(rawValue: nsEncoding)
    }()

    /// 自动根据 HTTP 响应头、HTML Meta 标签、BOM 及二进制统计检测并解码（坏字节容错，避免整书乱码）
    public static func decode(data: Data, response: HTTPURLResponse? = nil) -> String {
        guard !data.isEmpty else { return "" }

        if let headerDecoded = decodeFromHTTPHeader(data: data, response: response) {
            return headerDecoded
        }
        if let metaDecoded = decodeFromMetaCharset(data: data) {
            return metaDecoded.trimmingLeadingBOM()
        }
        if let bomDecoded = decodeWithBOM(data: data) {
            return bomDecoded
        }
        if let utf16NoBOM = decodeUTF16WithoutBOMIfLikely(data: data) {
            return utf16NoBOM
        }
        if let strictDecoded = decodeWithStrictEncodings(data: data) {
            return strictDecoded
        }
        if let lossy = decodeWithSuggestedEncodings(data: data) {
            return lossy
        }
        return (String(data: data, encoding: .isoLatin1) ?? "").trimmingLeadingBOM()
    }

    private static func decodeFromHTTPHeader(data: Data, response: HTTPURLResponse?) -> String? {
        guard let response,
              let textEncodingName = response.textEncodingName?.lowercased(),
              let encoding = stringEncoding(from: textEncodingName),
              let decoded = String(data: data, encoding: encoding) else {
            return nil
        }
        return decoded.trimmingLeadingBOM()
    }

    private static func decodeWithStrictEncodings(data: Data) -> String? {
        if let utf8String = String(data: data, encoding: .utf8) {
            return utf8String.trimmingLeadingBOM()
        }
        if isLikelyUTF8Sample(data) {
            return decodeLossyUTF8(data).trimmingLeadingBOM()
        }
        if let gbkString = String(data: data, encoding: gbkEncoding) {
            return gbkString.trimmingLeadingBOM()
        }
        if let big5String = String(data: data, encoding: big5Encoding) {
            return big5String.trimmingLeadingBOM()
        }
        return nil
    }

    private static func decodeWithSuggestedEncodings(data: Data) -> String? {
        var converted: NSString?
        let options: [StringEncodingDetectionOptionsKey: Any] = [
            .allowLossyKey: true,
            .suggestedEncodingsKey: [
                gbkEncoding.rawValue,
                big5Encoding.rawValue,
                String.Encoding.utf8.rawValue,
                String.Encoding.utf16LittleEndian.rawValue,
                String.Encoding.utf16BigEndian.rawValue,
            ],
        ]
        _ = NSString.stringEncoding(
            for: data,
            encodingOptions: options,
            convertedString: &converted,
            usedLossyConversion: nil)
        guard let lossy = converted as String?, !lossy.isEmpty else {
            return nil
        }
        return lossy.trimmingLeadingBOM()
    }

    private static func decodeLossyUTF8(_ data: Data) -> String {
        var result = ""
        result.reserveCapacity(data.count)
        var iterator = data.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case let .scalarValue(scalar):
                result.unicodeScalars.append(scalar)

            case .emptyInput:
                return result

            case .error:
                result.append("\u{FFFD}")
            }
        }
    }

    /// 根据编码名称字符串获取 String.Encoding
    public static func stringEncoding(from charsetName: String) -> String.Encoding? {
        let cleaned = charsetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch cleaned {
        case "utf-8", "utf8":
            return .utf8

        case "gbk", "gb2312", "gb18030":
            return gbkEncoding

        case "big5", "big-5":
            return big5Encoding

        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(cleaned as CFString)
            guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        }
    }

    /// 使用指定编码进行百分号 URL 编码 (对齐 Android URLEncoder.encode(str, enc))
    public static func percentEncode(string: String, encoding: String.Encoding) -> String {
        guard let data = string.data(using: encoding) else { return string }
        return data.map { byte -> String in
            isUnreservedURLByte(byte) ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
        }.joined()
    }

    private static func isUnreservedURLByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x41 ... 0x5A, 0x61 ... 0x7A, 0x30 ... 0x39, 0x2D, 0x5F, 0x2E, 0x7E:
            return true

        default:
            return false
        }
    }

    /// GBK / GB2312 百分号编码
    public static func percentEncodeGBK(_ string: String) -> String {
        percentEncode(string: string, encoding: gbkEncoding)
    }

    private static func decodeFromMetaCharset(data: Data) -> String? {
        let prefixData = data.prefix(min(data.count, 1024))
        guard let asciiPrefix = String(data: prefixData, encoding: .isoLatin1)?.lowercased() else {
            return nil
        }
        let gbkMarkers = [
            "charset=gbk", "charset=\"gbk\"",
            "charset=gb2312", "charset=\"gb2312\"",
            "charset=gb18030", "charset=\"gb18030\"",
        ]
        if gbkMarkers.contains(where: { asciiPrefix.contains($0) }) {
            return String(data: data, encoding: gbkEncoding)
        }
        if asciiPrefix.contains("charset=big5") || asciiPrefix.contains("charset=\"big5\"") {
            return String(data: data, encoding: big5Encoding)
        }
        return nil
    }

    private static func decodeWithBOM(data: Data) -> String? {
        let header = Array(data.prefix(3))
        if header.count >= 3, header[0] == 0xEF, header[1] == 0xBB, header[2] == 0xBF {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if header.count >= 2,
           (header[0] == 0xFF && header[1] == 0xFE) || (header[0] == 0xFE && header[1] == 0xFF) {
            return String(data: data, encoding: .utf16)?.trimmingLeadingBOM()
        }
        return nil
    }

    private static func decodeUTF16WithoutBOMIfLikely(data: Data) -> String? {
        guard data.count >= 16, data.count % 2 == 0 else { return nil }
        let sample = data.prefix(2048)
        var oddZero = 0
        var evenZero = 0
        let pairs = sample.count / 2
        for idx in 0 ..< pairs {
            if sample[sample.startIndex + idx * 2] == 0 { evenZero += 1 }
            if sample[sample.startIndex + idx * 2 + 1] == 0 { oddZero += 1 }
        }
        if oddZero > pairs / 4 && evenZero < pairs / 16 {
            return String(data: data, encoding: .utf16LittleEndian)?.trimmingLeadingBOM()
        }
        if evenZero > pairs / 4 && oddZero < pairs / 16 {
            return String(data: data, encoding: .utf16BigEndian)?.trimmingLeadingBOM()
        }
        return nil
    }

    private static func isLikelyUTF8Sample(_ data: Data) -> Bool {
        let sample = Array(data.prefix(65536))
        var index = 0
        var validMultibyte = 0
        var invalidBytes = 0
        while index < sample.count {
            let leadByte = sample[index]
            if leadByte < 0x80 {
                index += 1
                continue
            }
            guard let seqLen = utf8SequenceLength(for: leadByte) else {
                invalidBytes += 1
                index += 1
                continue
            }
            guard index + seqLen <= sample.count else { break }
            if hasValidUTF8Continuations(in: sample, start: index, length: seqLen) {
                validMultibyte += 1
                index += seqLen
            } else {
                invalidBytes += 1
                index += 1
            }
        }
        return validMultibyte >= 8 && invalidBytes * 10 <= validMultibyte
    }

    private static func utf8SequenceLength(for leadByte: UInt8) -> Int? {
        if (leadByte & 0xE0) == 0xC0, leadByte >= 0xC2 {
            return 2
        }
        if (leadByte & 0xF0) == 0xE0 {
            return 3
        }
        if (leadByte & 0xF8) == 0xF0, leadByte <= 0xF4 {
            return 4
        }
        return nil
    }

    private static func hasValidUTF8Continuations(in sample: [UInt8], start: Int, length: Int) -> Bool {
        for offset in 1 ..< length where (sample[start + offset] & 0xC0) != 0x80 {
            return false
        }
        return true
    }
}

private extension String {
    func trimmingLeadingBOM() -> String {
        if hasPrefix("\u{FEFF}") {
            return String(dropFirst())
        }
        return self
    }
}
