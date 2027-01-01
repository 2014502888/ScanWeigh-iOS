import Foundation

/// 重量数据解析器，复刻 Android 端 MultiFormatScanActivity.parse() 逻辑，
/// 并兼容电子秤通讯格式说明（Co1）中的 ASCII 帧格式：
///   正数：54.3200=   （8 字节 ASCII，'=' 为帧尾）
///   负数：54.320-=   （负号在数字后）
/// 以及源码中解析的格式：ST 12.34kg / US 1.234kg / OL xxx
enum WeightParser {

    /// 从秤返回的原始数据（hex 字符串，如 "53 54 20 31 32 2E 33 34 6B 67"）中提取重量文本（kg）
    /// - Returns: 重量字符串（如 "12.34"），解析失败返回 "0"
    static func parseWeight(fromHex hexString: String) -> String {
        let trimmed = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "0" }

        // hex → 字节 → ASCII
        let hexParts = trimmed.split(separator: " ")
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hexParts.count)
        for part in hexParts {
            guard let byte = UInt8(part, radix: 16) else { continue }
            bytes.append(byte)
        }
        let dataString = String(bytes: bytes, encoding: .ascii) ?? ""

        return parseWeight(fromASCII: dataString)
    }

    /// 从 ASCII 字符串中提取重量（kg），兼容多种秤的帧格式
    static func parseWeight(fromASCII raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "0" }

        // 1. 找到第一个数字 / '.' / '-' 的起始位置
        var startIndex: String.Index?
        for (i, ch) in s.enumerated() {
            if ch.isNumber || ch == "." || ch == "-" {
                startIndex = s.index(s.startIndex, offsetBy: i)
                break
            }
        }
        guard let start = startIndex else { return "0" }

        // 2. 从起点连续收集数字 / 小数点 / 负号，遇到其他字符（kg、=、字母等）停止
        var token = ""
        for ch in s[start...] {
            if ch.isNumber || ch == "." || ch == "-" {
                token.append(ch)
            } else {
                break
            }
        }
        guard !token.isEmpty else { return "0" }

        // 3. 处理 Co1 格式的尾部负号："54.320-" → "-54.320"
        if token.hasSuffix("-") && token.count > 1 {
            token = "-" + token.dropLast()
        }
        // 清理：去掉多余小数点 / 空白
        token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(token) else { return "0" }

        // 4. 规格化输出（去掉无意义前导 0 与尾 0，如 "054.3200" → "54.32"）
        return trimNumber(value)
    }

    /// 数字规格化：去除多余前导零 / 尾随零
    private static func trimNumber(_ value: Double) -> String {
        if value == 0 { return "0" }
        var text = String(value)
        // "12.0" → "12"；"12.340" → "12.34"
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    /// 是否有效的 13 位数字条码（与 Android 端一致：13 位、全数字、1/8/9 开头）
    static func isValidCode(_ code: String) -> Bool {
        code.count == 13 && code.allSatisfy({ $0.isNumber }) && isLimitCode(code)
    }

    /// 限制条码开头：1 / 8 / 9（对应 Android isLimitCode）
    private static func isLimitCode(_ code: String) -> Bool {
        code.hasPrefix("1") || code.hasPrefix("8") || code.hasPrefix("9")
    }
}
