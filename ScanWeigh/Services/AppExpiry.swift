import Foundation

/// 应用过期检查，对应 Android 端 MainActivity.isAppExpired() / EXPIRY_DATE = "2099-12-1"
enum AppExpiry {

    /// 过期日期（与 Android 端一致）
    static let expiryDateString = "2099-12-1"

    /// 过期日期比较用的日期格式化器（复用，避免每次调用重复创建）
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-M-d"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func isExpired(now: Date = Date()) -> Bool {
        guard let expiry = dateFormatter.date(from: expiryDateString),
              let today = dateFormatter.date(from: dateFormatter.string(from: now)) else {
            return false
        }
        return today >= expiry
    }
}
