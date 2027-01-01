import Foundation
import SQLite3

/// SQLite 绑定文本时让 SQLite 立即拷贝字符串（避免 Swift 临时 NSString 指针提前释放）
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 数据库服务，对应 Android 端 Room + HistoricalDataDao / ExportRecordDao
/// 使用系统自带 SQLite（零第三方依赖），表结构与 Android 端一致：
///   historicalData(id, code UNIQUE, weight, date, time)
///   exportRecord(id, exportName, date, time, codes)
final class DatabaseService {

    static let shared = DatabaseService()

    private var db: OpaquePointer?

    private init() {
        openDatabase()
        createTable()
        createExportTable()
    }

    // MARK: - 打开 / 建表

    private func openDatabase() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dbPath = dir.appendingPathComponent("scanweigh.db").path

        if sqlite3_open(dbPath, &db) != SQLITE_OK {
            print("SQLite 打开失败: \(dbPath)")
            db = nil
        }
    }

    private func createTable() {
        let sql = """
        CREATE TABLE IF NOT EXISTS historicalData (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            code TEXT NOT NULL UNIQUE,
            weight TEXT NOT NULL,
            date TEXT NOT NULL,
            time TEXT NOT NULL
        );
        """
        execute(sql)
    }

    private func createExportTable() {
        let sql = """
        CREATE TABLE IF NOT EXISTS exportRecord (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            exportName TEXT NOT NULL,
            date TEXT NOT NULL,
            time TEXT NOT NULL,
            codes TEXT NOT NULL
        );
        """
        execute(sql)
    }

    // MARK: - 历史记录增删查（对应 Android HistoricalDataDao）

    /// @Insert(onConflict = IGNORE)：code 冲突时忽略，返回是否插入成功
    @discardableResult
    func insert(code: String, weight: String, date: String, time: String) -> Bool {
        let sql = "INSERT OR IGNORE INTO historicalData (code, weight, date, time) VALUES (?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        let bindsOK = sqlite3_bind_text(stmt, 1, (code as NSString).utf8String, -1, SQLITE_TRANSIENT) == SQLITE_OK
            && sqlite3_bind_text(stmt, 2, (weight as NSString).utf8String, -1, SQLITE_TRANSIENT) == SQLITE_OK
            && sqlite3_bind_text(stmt, 3, (date as NSString).utf8String, -1, SQLITE_TRANSIENT) == SQLITE_OK
            && sqlite3_bind_text(stmt, 4, (time as NSString).utf8String, -1, SQLITE_TRANSIENT) == SQLITE_OK
        var inserted = false
        if bindsOK && sqlite3_step(stmt) == SQLITE_DONE {
            // INSERT OR IGNORE 遇到重复单号时不会报错但 changes=0，按未插入处理
            inserted = sqlite3_changes(db) > 0
        }
        sqlite3_finalize(stmt)
        return inserted
    }

    @discardableResult
    func deleteByCode(_ code: String) -> Bool {
        execute("DELETE FROM historicalData WHERE code = '\(escape(code))';")
    }

    @discardableResult
    func deleteByDate(_ date: String) -> Bool {
        execute("DELETE FROM historicalData WHERE date = '\(escape(date))';")
    }

    /// SELECT * FROM historicalData WHERE date = :date ORDER BY time DESC
    func queryByDate(_ date: String) -> [HistoricalData] {
        let sql = "SELECT id, code, weight, date, time FROM historicalData WHERE date = '\(escape(date))' ORDER BY time DESC;"
        var stmt: OpaquePointer?
        var rows: [HistoricalData] = []

        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return rows
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let code = textColumn(stmt, 1)
            let weight = textColumn(stmt, 2)
            let date = textColumn(stmt, 3)
            let time = textColumn(stmt, 4)
            rows.append(HistoricalData(id: id, code: code, weight: weight, date: date, time: time))
        }
        sqlite3_finalize(stmt)
        return rows
    }

    /// 查询某条码是否已存在（扫码去重用）
    func exists(code: String) -> Bool {
        let sql = "SELECT COUNT(*) FROM historicalData WHERE code = '\(escape(code))';"
        var stmt: OpaquePointer?
        defer { if stmt != nil { sqlite3_finalize(stmt) } }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int(stmt, 0) > 0
        }
        return false
    }

    /// 按单号查询完整历史记录（已入库重复时显示原有记录用）
    func fetchByCode(_ code: String) -> HistoricalData? {
        let sql = "SELECT id, code, weight, date, time FROM historicalData WHERE code = '\(escape(code))' LIMIT 1;"
        var stmt: OpaquePointer?
        defer { if stmt != nil { sqlite3_finalize(stmt) } }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return HistoricalData(
                id: sqlite3_column_int64(stmt, 0),
                code: textColumn(stmt, 1),
                weight: textColumn(stmt, 2),
                date: textColumn(stmt, 3),
                time: textColumn(stmt, 4)
            )
        }
        return nil
    }

    // MARK: - 导出折叠记录（对应 Android ExportRecordDao）

    @discardableResult
    func insertExportRecord(id: Int64 = 0, exportName: String, date: String, time: String, codes: String) -> Int64 {
        if id > 0 {
            let sql = "UPDATE exportRecord SET exportName = ?, date = ?, time = ?, codes = ? WHERE id = \(id);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            sqlite3_bind_text(stmt, 1, (exportName as NSString).utf8String, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, (date as NSString).utf8String, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, (time as NSString).utf8String, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 4, (codes as NSString).utf8String, -1, SQLITE_TRANSIENT)
            let ok = sqlite3_step(stmt) == SQLITE_DONE
            sqlite3_finalize(stmt)
            return ok ? id : 0
        }
        let sql = "INSERT INTO exportRecord (exportName, date, time, codes) VALUES (?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        sqlite3_bind_text(stmt, 1, (exportName as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, (date as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, (time as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, (codes as NSString).utf8String, -1, SQLITE_TRANSIENT)
        let ok = sqlite3_step(stmt) == SQLITE_DONE
        sqlite3_finalize(stmt)
        return ok ? sqlite3_last_insert_rowid(db) : 0
    }

    /// 当天同名合并：追加单号（去重）+ 更新时间；不同名新建
    @discardableResult
    func saveExportRecord(exportName: String, date: String, time: String, codes: [String]) -> Bool {
        guard !codes.isEmpty else { return false }
        let existing = queryExportByDate(date).first(where: { $0.exportName == exportName })
        if let existing = existing {
            var merged = existing.codeList
            for code in codes where !merged.contains(code) {
                merged.append(code)
            }
            return insertExportRecord(id: existing.id,
                                      exportName: exportName,
                                      date: date,
                                      time: time,
                                      codes: merged.joined(separator: ",")) > 0
        }
        return insertExportRecord(exportName: exportName,
                                  date: date,
                                  time: time,
                                  codes: codes.joined(separator: ",")) > 0
    }

    func queryExportByDate(_ date: String) -> [ExportRecord] {
        let sql = "SELECT id, exportName, date, time, codes FROM exportRecord WHERE date = '\(escape(date))' ORDER BY id ASC;"
        var stmt: OpaquePointer?
        var rows: [ExportRecord] = []
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return rows }
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(ExportRecord(
                id: sqlite3_column_int64(stmt, 0),
                exportName: textColumn(stmt, 1),
                date: textColumn(stmt, 2),
                time: textColumn(stmt, 3),
                codes: textColumn(stmt, 4)
            ))
        }
        sqlite3_finalize(stmt)
        return rows
    }

    @discardableResult
    func deleteExportRecord(id: Int64) -> Bool {
        execute("DELETE FROM exportRecord WHERE id = \(id);")
    }

    @discardableResult
    func deleteExportByDate(_ date: String) -> Bool {
        execute("DELETE FROM exportRecord WHERE date = '\(escape(date))';")
    }

    /// 事务删除某天的历史记录与导出折叠记录
    @discardableResult
    func deleteDateEverywhere(_ date: String) -> Bool {
        execute("BEGIN IMMEDIATE TRANSACTION;")
        let historyOK = deleteByDate(date)
        let exportOK = deleteExportByDate(date)
        if historyOK && exportOK {
            execute("COMMIT;")
        } else {
            execute("ROLLBACK;")
        }
        return historyOK && exportOK
    }

    /// 从所有导出折叠记录中移除指定单号；折叠为空时删除该折叠记录
    @discardableResult
    func removeCodeFromExportRecords(_ code: String) -> Bool {
        let sql = "SELECT id, exportName, date, time, codes FROM exportRecord;"
        var stmt: OpaquePointer?
        var records: [(Int64, String, String, String, String)] = []
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        while sqlite3_step(stmt) == SQLITE_ROW {
            records.append((
                sqlite3_column_int64(stmt, 0),
                textColumn(stmt, 1),
                textColumn(stmt, 2),
                textColumn(stmt, 3),
                textColumn(stmt, 4)
            ))
        }
        sqlite3_finalize(stmt)

        var ok = true
        for record in records {
            let codes = record.4.split(separator: ",").map(String.init).filter { !$0.isEmpty }
            guard codes.contains(code) else { continue }
            let remaining = codes.filter { $0 != code }
            if remaining.isEmpty {
                ok = deleteExportRecord(id: record.0) && ok
            } else {
                ok = insertExportRecord(id: record.0,
                                        exportName: record.1,
                                        date: record.2,
                                        time: record.3,
                                        codes: remaining.joined(separator: ",")) > 0 && ok
            }
        }
        return ok
    }

    /// 事务删除单号：同时从历史记录与所有导出折叠记录中清理，避免折叠内残留已删单号
    @discardableResult
    func deleteCodeEverywhere(_ code: String) -> Bool {
        execute("BEGIN IMMEDIATE TRANSACTION;")
        let historyOK = deleteByCode(code)
        let exportOK = removeCodeFromExportRecords(code)
        if historyOK && exportOK {
            execute("COMMIT;")
        } else {
            execute("ROLLBACK;")
        }
        return historyOK && exportOK
    }

    // MARK: - 工具

    private func execute(_ sql: String) -> Bool {
        var errMsg: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if result != SQLITE_OK, let errMsg = errMsg {
            print("SQLite 执行失败: \(String(cString: errMsg))")
            sqlite3_free(errMsg)
        }
        return result == SQLITE_OK
    }

    private func textColumn(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: c)
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "'", with: "''")
    }
}
