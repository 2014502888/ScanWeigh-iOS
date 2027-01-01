import Foundation

/// 历史称重记录，对应 Android 端 Room 实体 HistoricalDataDB
/// 表名 historicalData，字段: id(code 唯一) / weight(克) / date(yyyy-M-d) / time(yyyy-MM-dd HH:mm:ss)
struct HistoricalData: Identifiable, Equatable {
    var id: Int64 = 0
    var code: String       // 单号（13 位数字）
    var weight: String     // 重量（克），字符串存储与 Android 一致
    var date: String       // 日期 yyyy-M-d
    var time: String       // 时间 yyyy-MM-dd HH:mm:ss
}

/// 导出折叠记录，对应 Android 端 ExportRecordDB
/// codes 为英文逗号分隔的单号列表；同一天同名导出合并单号、更新时间
struct ExportRecord: Identifiable, Equatable {
    var id: Int64 = 0
    var exportName: String
    var date: String
    var time: String       // yyyy-MM-dd HH:mm
    var codes: String

    var codeList: [String] {
        codes.split(separator: ",").map(String.init).filter { !$0.isEmpty }
    }
}
