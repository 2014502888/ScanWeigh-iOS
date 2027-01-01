import Foundation
import Combine

/// 应用设置（UserDefaults 持久化），对应 Android 端 SharedPreferences
/// 包含：固定重量、提示、摄像头扫码设置、导出列设置
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    // MARK: - 重量 / 提示

    /// 左边锁定重量（克），默认 950
    @Published var leftLockGrams: Int {
        didSet { defaults.set(leftLockGrams, forKey: "leftLockGrams") }
    }

    /// 右边锁定重量（克），默认 1200
    @Published var rightLockGrams: Int {
        didSet { defaults.set(rightLockGrams, forKey: "rightLockGrams") }
    }

    /// 扫码成功声音提示开关，默认开
    @Published var soundEnabled: Bool {
        didSet { defaults.set(soundEnabled, forKey: "soundEnabled") }
    }

    /// 扫码成功震动开关，默认开
    @Published var vibrationEnabled: Bool {
        didSet { defaults.set(vibrationEnabled, forKey: "vibrationEnabled") }
    }

    // MARK: - 摄像头扫码设置（对应 Android SettingPrefs 摄像头 key）

    /// 高灵敏度识别：连续失败后补扫全屏上下区域并轮换增强策略，默认开启
    @Published var highSensitivity: Bool {
        didSet { defaults.set(highSensitivity, forKey: "camera_high_sensitivity") }
    }

    /// 小码/远景模式：2 倍变焦，默认关闭
    @Published var smallCodeZoom: Bool {
        didSet { defaults.set(smallCodeZoom, forKey: "camera_small_code_zoom") }
    }

    /// 强光/反光模式：压暗曝光，默认关闭
    @Published var hardLightMode: Bool {
        didSet { defaults.set(hardLightMode, forKey: "camera_hard_light_mode") }
    }

    /// 自动对焦总开关：开启=连续对焦+失败定时中心对焦；关闭=锁定焦距，扫码成功/点击画面临时对焦一次
    @Published var autoFocusEnabled: Bool {
        didSet { defaults.set(autoFocusEnabled, forKey: "auto_focus_enabled_v2") }
    }

    /// 自动对焦间隔（毫秒），100~5000，默认 500
    @Published var autoFocusIntervalMs: Int {
        didSet {
            let safe = min(max(autoFocusIntervalMs, 100), 5000)
            if safe != autoFocusIntervalMs {
                autoFocusIntervalMs = safe
            }
            defaults.set(safe, forKey: "camera_af_interval_ms")
        }
    }

    /// 扫码间隔（毫秒）：只支持 500 / 1000 / 2000，默认 1000
    @Published var scanCooldownMs: Int {
        didSet {
            let safe = [500, 1000, 2000].contains(scanCooldownMs) ? scanCooldownMs : 1000
            if safe != scanCooldownMs {
                scanCooldownMs = safe
            }
            defaults.set(safe, forKey: "camera_scan_cooldown_ms")
        }
    }

    // MARK: - 导出设置（单号固定导出，重量/时间可选）

    @Published var exportIncludeWeight: Bool {
        didSet { defaults.set(exportIncludeWeight, forKey: "export_include_weight") }
    }

    @Published var exportIncludeTime: Bool {
        didSet { defaults.set(exportIncludeTime, forKey: "export_include_time") }
    }

    /// 导出默认文件名开关：关闭时文件名默认留空，由用户自行输入
    @Published var exportDefaultNameEnabled: Bool {
        didSet { defaults.set(exportDefaultNameEnabled, forKey: "export_default_name_enabled") }
    }

    /// 导出默认文件名里的客户名（如「张子忠」），默认空
    @Published var exportCustomerName: String {
        didSet { defaults.set(exportCustomerName, forKey: "export_customer_name") }
    }

    private init() {
        leftLockGrams = defaults.object(forKey: "leftLockGrams") as? Int ?? 950
        rightLockGrams = defaults.object(forKey: "rightLockGrams") as? Int ?? 1200
        soundEnabled = defaults.object(forKey: "soundEnabled") as? Bool ?? true
        vibrationEnabled = defaults.object(forKey: "vibrationEnabled") as? Bool ?? true

        highSensitivity = defaults.object(forKey: "camera_high_sensitivity") as? Bool ?? true
        smallCodeZoom = defaults.object(forKey: "camera_small_code_zoom") as? Bool ?? false
        hardLightMode = defaults.object(forKey: "camera_hard_light_mode") as? Bool ?? false
        autoFocusEnabled = defaults.object(forKey: "auto_focus_enabled_v2") as? Bool ?? true
        let afMs = defaults.object(forKey: "camera_af_interval_ms") as? Int ?? 500
        autoFocusIntervalMs = min(max(afMs, 100), 5000)
        let cooldown = defaults.object(forKey: "camera_scan_cooldown_ms") as? Int ?? 1000
        scanCooldownMs = [500, 1000, 2000].contains(cooldown) ? cooldown : 1000

        exportIncludeWeight = defaults.object(forKey: "export_include_weight") as? Bool ?? true
        exportIncludeTime = defaults.object(forKey: "export_include_time") as? Bool ?? true
        exportDefaultNameEnabled = defaults.object(forKey: "export_default_name_enabled") as? Bool ?? false
        exportCustomerName = defaults.string(forKey: "export_customer_name") ?? ""
    }
}
