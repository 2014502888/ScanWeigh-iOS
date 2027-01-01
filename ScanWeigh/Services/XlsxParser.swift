import Foundation
import Compression

/// 内嵌 XLSX 解析结果
struct XlsxSheet {
    let headers: [String]
    let rows: [[String]]
}

/// 零第三方依赖的轻量 XLSX 读取器（ZIP 解包 + sharedStrings + 首个 worksheet XML）
enum XlsxParser {

    static func parse(url: URL) -> XlsxSheet? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let entries = readZipEntries(data)
        guard !entries.isEmpty else { return nil }

        // 共享字符串表（可能不存在）
        var sharedStrings: [String] = []
        if let sharedData = entries["xl/sharedStrings.xml"] {
            let delegate = SharedStringsDelegate()
            let parser = XMLParser(data: sharedData)
            parser.delegate = delegate
            parser.parse()
            sharedStrings = delegate.strings
        }

        // 取第一个 worksheet
        let sheetNames = entries.keys.filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }.sorted()
        guard let sheetName = sheetNames.first, let sheetData = entries[sheetName] else { return nil }

        let delegate = SheetDelegate(sharedStrings: sharedStrings)
        let parser = XMLParser(data: sheetData)
        parser.delegate = delegate
        parser.parse()

        // 过滤全空行
        let nonEmpty = delegate.rows.filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        guard let first = nonEmpty.first else { return nil }
        let headers = first
        var rows = Array(nonEmpty.dropFirst())
        while let last = rows.last, last.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            rows.removeLast()
        }
        return XlsxSheet(headers: headers, rows: rows)
    }

    // MARK: - ZIP 读取（支持 stored / deflate）

    private static func readZipEntries(_ data: Data) -> [String: Data] {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count > 22 else { return [:] }

        // 找到 End of Central Directory（签名 0x06054b50）
        let maxBack = min(count, 65557)
        var eocd = -1
        var i = count - 22
        let minIndex = count - maxBack
        while i >= minIndex {
            if bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0, eocd + 22 <= count else { return [:] }

        let entryCount = readU16(bytes, eocd + 10)
        let cdOffset = readU32(bytes, eocd + 16)
        var offset = cdOffset
        var result: [String: Data] = [:]

        for _ in 0..<entryCount {
            guard offset + 46 <= count else { break }
            guard bytes[offset] == 0x50 && bytes[offset + 1] == 0x4B && bytes[offset + 2] == 0x01 && bytes[offset + 3] == 0x02 else { break }
            let method = readU16(bytes, offset + 10)
            let compressedSize = readU32(bytes, offset + 20)
            let uncompressedSize = readU32(bytes, offset + 24)
            let nameLen = readU16(bytes, offset + 28)
            let extraLen = readU16(bytes, offset + 30)
            let commentLen = readU16(bytes, offset + 32)
            let localOffset = readU32(bytes, offset + 42)
            guard offset + 46 + nameLen <= count else { break }
            let nameData = Data(bytes[(offset + 46)..<(offset + 46 + nameLen)])
            let name = String(data: nameData, encoding: .utf8) ?? ""
            offset += 46 + nameLen + extraLen + commentLen

            // 只解压需要的文件，减小内存/耗时
            guard name == "[Content_Types].xml" ||
                  name == "xl/workbook.xml" ||
                  name == "xl/sharedStrings.xml" ||
                  (name.hasPrefix("xl/worksheets/") && name.hasSuffix(".xml")) else { continue }

            guard localOffset + 30 <= count else { continue }
            guard bytes[localOffset] == 0x50 && bytes[localOffset + 1] == 0x4B && bytes[localOffset + 2] == 0x03 && bytes[localOffset + 3] == 0x04 else { continue }
            let localNameLen = readU16(bytes, localOffset + 26)
            let localExtraLen = readU16(bytes, localOffset + 28)
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataStart <= count, dataEnd <= count else { continue }
            let compressed = Array(bytes[dataStart..<dataEnd])

            var output: Data?
            if method == 0 {
                output = Data(compressed)
            } else if method == 8 {
                output = inflateRaw(compressed, expectedSize: uncompressedSize)
            }
            if let output = output {
                result[name] = output
            }
        }
        return result
    }

    private static func inflateRaw(_ src: [UInt8], expectedSize: Int) -> Data? {
        guard !src.isEmpty else { return Data() }
        let capacity = max(expectedSize, 1)
        var dst = [UInt8](repeating: 0, count: capacity)
        let decoded: Int = src.withUnsafeBufferPointer { srcPtr in
            dst.withUnsafeMutableBufferPointer { dstPtr in
                guard let s = srcPtr.baseAddress, let d = dstPtr.baseAddress else { return 0 }
                return compression_decode_buffer(d, capacity, s, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded > 0 else { return nil }
        return Data(dst.prefix(decoded))
    }

    private static func readU16(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset + 1 < bytes.count else { return 0 }
        return Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset + 3 < bytes.count else { return 0 }
        return Int(bytes[offset])
            | (Int(bytes[offset + 1]) << 8)
            | (Int(bytes[offset + 2]) << 16)
            | (Int(bytes[offset + 3]) << 24)
    }
}

// MARK: - sharedStrings 解析

private final class SharedStringsDelegate: NSObject, XMLParserDelegate {
    var strings: [String] = []
    private var current = ""
    private var inSI = false
    private var inT = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "si" {
            current = ""
            inSI = true
        } else if elementName == "t" && inSI {
            inT = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inT { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "t" {
            inT = false
        } else if elementName == "si" {
            strings.append(current)
            current = ""
            inSI = false
        }
    }
}

// MARK: - worksheet 解析

private final class SheetDelegate: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    var rows: [[String]] = []

    private var currentCells: [Int: String] = [:]
    private var maxCol = -1
    private var nextCol = 0
    private var cellRef = ""
    private var cellType = ""
    private var cellValue = ""
    private var inCell = false
    private var inV = false
    private var captureT = false

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
        super.init()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "row":
            currentCells = [:]
            maxCol = -1
            nextCol = 0
        case "c":
            inCell = true
            cellRef = attributeDict["r"] ?? ""
            cellType = attributeDict["t"] ?? ""
            cellValue = ""
            inV = false
            captureT = false
        case "v":
            if inCell { inV = true }
        case "t":
            if inCell { captureT = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inV || captureT {
            cellValue += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "v":
            inV = false
        case "t":
            captureT = false
        case "c":
            var value = cellValue
            if cellType == "s", let idx = Int(cellValue), idx >= 0, idx < sharedStrings.count {
                value = sharedStrings[idx]
            }
            let col: Int
            if cellRef.isEmpty {
                col = nextCol
            } else {
                col = columnIndex(from: cellRef)
            }
            currentCells[col] = value
            if col > maxCol { maxCol = col }
            nextCol = col + 1
            inCell = false
            inV = false
            captureT = false
            cellValue = ""
        case "row":
            let count = maxCol + 1
            if count > 0 {
                var row = [String](repeating: "", count: count)
                for (idx, value) in currentCells where idx >= 0 && idx < count {
                    row[idx] = value
                }
                rows.append(row)
            } else {
                rows.append([])
            }
            currentCells = [:]
            maxCol = -1
            nextCol = 0
        default:
            break
        }
    }

    /// "AB12" → 27
    private func columnIndex(from ref: String) -> Int {
        var result = 0
        for ch in ref.utf8 {
            if ch >= 65 && ch <= 90 {
                result = result * 26 + Int(ch - 64)
            } else if ch >= 97 && ch <= 122 {
                result = result * 26 + Int(ch - 96)
            } else {
                break
            }
        }
        return max(0, result - 1)
    }
}
