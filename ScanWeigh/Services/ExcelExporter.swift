import Foundation
import zlib

/// Excel 导出器，对应 Android 端 ExcelExporter
/// 零第三方依赖：直接生成标准 .xlsx（zip 容器 + OOXML）
/// 列设置：单号固定导出；重量/时间按设置动态加入；表头「单号」
final class ExcelExporter {

    /// 导出目录（临时目录下固定子目录，同名覆盖）
    static var exportDirectory: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scanweigh_export", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 导出历史数据到 xlsx 文件
    /// - Returns: 生成文件的 URL，失败返回 nil
    static func export(excelName: String,
                       dataList: [HistoricalData],
                       includeWeight: Bool? = nil,
                       includeTime: Bool? = nil) -> URL? {
        let settings = AppSettings.shared
        let withWeight = includeWeight ?? settings.exportIncludeWeight
        let withTime = includeTime ?? settings.exportIncludeTime

        let sanitizedName = sanitizeFileName(exportBaseName(excelName))
        guard !sanitizedName.isEmpty else { return nil }

        let fileName = "\(sanitizedName).xlsx"
        let fileURL = exportDirectory.appendingPathComponent(fileName)

        do {
            let zipData = try buildXlsx(dataList: dataList,
                                        includeWeight: withWeight,
                                        includeTime: withTime)
            try zipData.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            print("Excel 导出失败: \(error)")
            return nil
        }
    }

    /// 导出文件名去掉末尾手输的 .xlsx，避免最终生成 xxx.xlsx.xlsx
    static func exportBaseName(_ name: String) -> String {
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.lowercased().hasSuffix(".xlsx") {
            base = String(base.dropLast(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return base
    }

    /// 清洗文件名：去掉文件系统不允许的字符，避免导出失败
    static func sanitizeFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = name
            .components(separatedBy: invalid)
            .joined(separator: "_")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - xlsx 部件构建

    private static func buildXlsx(dataList: [HistoricalData],
                                  includeWeight: Bool,
                                  includeTime: Bool) throws -> Data {
        var entries: [ZipEntry] = []
        entries.append(ZipEntry(name: "[Content_Types].xml", data: Data(contentTypesXml.utf8)))
        entries.append(ZipEntry(name: "_rels/.rels", data: Data(relsXml.utf8)))
        entries.append(ZipEntry(name: "xl/workbook.xml", data: Data(workbookXml.utf8)))
        entries.append(ZipEntry(name: "xl/_rels/workbook.xml.rels", data: Data(workbookRelsXml.utf8)))
        entries.append(ZipEntry(name: "xl/styles.xml", data: Data(stylesXml.utf8)))
        entries.append(ZipEntry(name: "xl/worksheets/sheet1.xml",
                                data: Data(sheetXml(dataList: dataList,
                                                    includeWeight: includeWeight,
                                                    includeTime: includeTime).utf8)))
        return try createZip(entries: entries)
    }

    private static let contentTypesXml = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
    """

    private static let relsXml = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
    """

    private static let workbookXml = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="历史数据" sheetId="1" r:id="rId1"/></sheets></workbook>
    """

    private static let workbookRelsXml = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
    """

    private static let stylesXml = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><color rgb="FF000000"/><name val="Calibri"/><family val="2"/></font><font><b/><sz val="11"/><color rgb="FF000000"/><name val="Calibri"/><family val="2"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFD9D9D9"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
    """

    private static func sheetXml(dataList: [HistoricalData],
                                 includeWeight: Bool,
                                 includeTime: Bool) -> String {
        var headers = ["单号"]
        if includeWeight { headers.append("重量") }
        if includeTime { headers.append("时间") }

        var rows = ""
        rows += rowXml(headers, rowIndex: 1, style: 1)

        for (index, data) in dataList.enumerated() {
            var values = [data.code]
            if includeWeight { values.append(data.weight) }
            if includeTime { values.append(data.time) }
            rows += rowXml(values, rowIndex: index + 2, style: 0)
        }

        // 列宽：单号 18、重量 14、时间 22
        var cols = ""
        for (index, header) in headers.enumerated() {
            let width: Int
            switch header {
            case "单号": width = 18
            case "重量": width = 14
            default: width = 22
            }
            let colIndex = index + 1
            cols += "<col min=\"\(colIndex)\" max=\"\(colIndex)\" width=\"\(width)\" customWidth=\"1\"/>"
        }

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cols>\(cols)</cols><sheetData>\(rows)</sheetData></worksheet>
        """
    }

    private static func rowXml(_ values: [String], rowIndex: Int, style: Int) -> String {
        var cells = ""
        for (colIndex, value) in values.enumerated() {
            let ref = "\(columnLetter(colIndex))\(rowIndex)"
            let escaped = xmlEscape(value)
            cells += "<c r=\"\(ref)\" t=\"inlineStr\" s=\"\(style)\"><is><t>\(escaped)</t></is></c>"
        }
        return "<row r=\"\(rowIndex)\">\(cells)</row>"
    }

    private static func columnLetter(_ index: Int) -> String {
        var i = index
        var result = ""
        repeat {
            result = String(UnicodeScalar(65 + (i % 26))!) + result
            i = i / 26 - 1
        } while i >= 0
        return result
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    // MARK: - ZIP 打包（stored 模式，零依赖）

    private struct ZipEntry {
        let name: String
        let data: Data
    }

    private static func createZip(entries: [ZipEntry]) throws -> Data {
        var result = Data()
        var centralDirectory = Data()
        var offset: UInt32 = 0

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let crc: uLong = entry.data.isEmpty ? 0 : entry.data.withUnsafeBytes { raw -> uLong in
                crc32(0, raw.bindMemory(to: UInt8.self).baseAddress, uInt(entry.data.count))
            }
            let rawData = entry.data

            var local = Data()
            local.appendUInt32LE(0x04034b50)
            local.appendUInt16LE(20)
            local.appendUInt16LE(0x0800)
            local.appendUInt16LE(0)
            local.appendUInt16LE(0)
            local.appendUInt16LE(0)
            local.appendUInt32LE(UInt32(crc))
            local.appendUInt32LE(UInt32(rawData.count))
            local.appendUInt32LE(UInt32(rawData.count))
            local.appendUInt16LE(UInt16(nameBytes.count))
            local.appendUInt16LE(0)
            local.append(nameBytes)
            local.append(rawData)
            result.append(local)

            var central = Data()
            central.appendUInt32LE(0x02014b50)
            central.appendUInt16LE(20)
            central.appendUInt16LE(20)
            central.appendUInt16LE(0x0800)
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt32LE(UInt32(crc))
            central.appendUInt32LE(UInt32(rawData.count))
            central.appendUInt32LE(UInt32(rawData.count))
            central.appendUInt16LE(UInt16(nameBytes.count))
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt32LE(0)
            central.appendUInt32LE(offset)
            central.append(nameBytes)
            centralDirectory.append(central)

            offset += UInt32(local.count)
        }

        var eocd = Data()
        eocd.appendUInt32LE(0x06054b50)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(UInt16(entries.count))
        eocd.appendUInt16LE(UInt16(entries.count))
        eocd.appendUInt32LE(UInt32(centralDirectory.count))
        eocd.appendUInt32LE(offset)
        eocd.appendUInt16LE(0)

        result.append(centralDirectory)
        result.append(eocd)
        return result
    }
}

// MARK: - Data 扩展（小端写入）

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
