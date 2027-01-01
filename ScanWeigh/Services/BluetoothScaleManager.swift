import Foundation
import CoreBluetooth

/// 电子秤蓝牙管理（BLE），对应 Android 端 DeviceCommunicateHelper + BluetoothConnectProvider
///
/// 说明：Android 版使用经典蓝牙 SPP 连接 FAYA / JNT 电子秤；
/// iOS 的 CoreBluetooth 仅支持 BLE（低功耗蓝牙）。
/// 本类采用通用策略：扫描名称以 FAYA / JNT 开头的设备，
/// 连接后自动发现服务，订阅第一个具备 Notify 属性的特征值作为数据通道。
/// 若你的秤使用特定 Service/Characteristic UUID，可在 `preferredServiceUUID` /
/// `preferredNotifyUUID` 中指定，将优先匹配。
final class BluetoothScaleManager: NSObject, ObservableObject {

    static let shared = BluetoothScaleManager()

    /// 可在此指定秤的 Service UUID（十六进制字符串，如 "FFE0"），为空则自动发现
    var preferredServiceUUID: String? = nil
    /// 可在此指定秤的 Notify 特征 UUID（如 "FFE1"），为空则自动选择第一个可通知特征
    var preferredNotifyUUID: String? = nil

    /// 设备名匹配规则（与 Android 端一致：FAYA 精确 / JNT 前缀）
    func isScaleDevice(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return name == "FAYA" || name.hasPrefix("JNT")
    }

    enum State {
        case idle            // 未扫描
        case scanning        // 扫描中
        case connecting      // 连接中
        case connected       // 已连接
        case disconnected    // 已断开
    }

    @Published var state: State = .idle
    @Published var scannedDevices: [ScaleDevice] = []
    @Published var connectedDevice: ScaleDevice?
    /// 秤返回的最新原始数据（hex 字符串，空格分隔，与 Android 端 deviceReviceData 一致）
    @Published var lastHexData: String = ""
    /// 错误信息（供 UI 提示）
    @Published var lastError: String?

    struct ScaleDevice: Identifiable, Equatable {
        let id: UUID
        let name: String
        var rssi: NSNumber?

        static func == (lhs: ScaleDevice, rhs: ScaleDevice) -> Bool {
            lhs.id == rhs.id
        }
    }

    private var centralManager: CBCentralManager!
    private var peripheral: CBPeripheral?
    /// 蓝牙尚未就绪时缓存的扫描请求
    private var pendingScan = false
    /// 扫描超时计时
    private var scanTimer: Timer?
    /// 连接超时计时
    private var connectTimer: Timer?
    /// 是否为用户手动断开（手动断开不提示"电子秤已断开"）
    private var manualDisconnect = false
    /// 本次扫描发现的外设缓存（identifier → CBPeripheral）：
    /// 连接时优先复用扫描到的对象，避免 retrievePeripherals 对未连接过的新设备返回空导致连不上
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]

    private override init() {
        super.init()
        // 懒创建：不在 App 启动时初始化，避免蓝牙未打开时系统自动弹出"打开蓝牙"提示；
        // 仅在用户点击"链接电子秤"（首次 startScan）时才创建，此时弹窗才出现。
    }

    /// 确保 centralManager 已创建（懒加载）
    private func ensureCentralManager() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: nil)
        }
    }

    // MARK: - 对外接口

    /// 开始扫描电子秤
    func startScan() {
        ensureCentralManager()
        lastError = nil
        scannedDevices = []
        guard let centralManager = centralManager, centralManager.state == .poweredOn else {
            pendingScan = true
            return
        }
        pendingScan = false
        state = .scanning
        centralManager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        // 8 秒后停止扫描
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            self?.stopScan()
        }
    }

    func stopScan() {
        pendingScan = false
        scanTimer?.invalidate()
        scanTimer = nil
        guard let centralManager = centralManager, centralManager.state == .poweredOn else {
            if state == .scanning { state = .idle }
            return
        }
        centralManager.stopScan()
        if state == .scanning { state = .idle }
    }

    /// 连接指定设备
    func connect(to device: ScaleDevice) {
        stopScan()
        ensureCentralManager()
        state = .connecting
        guard let centralManager = centralManager else {
            lastError = "蓝牙不可用，请检查手机蓝牙"
            state = .disconnected
            return
        }
        guard centralManager.state == .poweredOn else {
            lastError = "请打开手机蓝牙"
            state = .disconnected
            return
        }
        // 优先复用本次扫描发现的外设对象；兜底用 retrieve（之前连接过的设备）
        guard let target = discoveredPeripherals[device.id]
                ?? centralManager.retrievePeripherals(withIdentifiers: [device.id]).first else {
            lastError = "未找到设备，请重新扫描"
            state = .disconnected
            return
        }
        manualDisconnect = false
        peripheral = target
        target.delegate = self
        centralManager.connect(target, options: nil)
        connectTimer?.invalidate()
        connectTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            guard let self = self, self.state != .connected else { return }
            self.lastError = "连接超时，请确认电子秤处于开机状态"
            self.manualDisconnect = true
            if let p = self.peripheral, let central = self.centralManager {
                central.cancelPeripheralConnection(p)
            }
            self.state = .disconnected
        }
    }

    /// 断开连接
    func disconnect() {
        connectTimer?.invalidate()
        connectTimer = nil
        lastError = nil
        connectedDevice = nil
        if let peripheral = peripheral, let centralManager = centralManager {
            manualDisconnect = true
            centralManager.cancelPeripheralConnection(peripheral)
        } else {
            manualDisconnect = false
        }
        state = .disconnected
    }

    // MARK: - 内部

    private func byteArrayToHexString(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

// MARK: - CBCentralManagerDelegate

extension BluetoothScaleManager: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if pendingScan {
                pendingScan = false
                startScan()
            }
        case .poweredOff:
            connectTimer?.invalidate()
            connectTimer = nil
            state = .disconnected
            lastError = "请打开手机蓝牙"
            scannedDevices = []
        case .unauthorized:
            connectTimer?.invalidate()
            connectTimer = nil
            state = .disconnected
            lastError = "未授权蓝牙，请在设置中允许"
        case .unsupported:
            connectTimer?.invalidate()
            connectTimer = nil
            state = .disconnected
            lastError = "此设备不支持蓝牙BLE"
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        guard isScaleDevice(name) else { return }
        // 缓存外设对象，供 connect 使用
        discoveredPeripherals[peripheral.identifier] = peripheral
        let device = ScaleDevice(id: peripheral.identifier,
                                 name: name ?? "未知设备",
                                 rssi: RSSI)
        if !scannedDevices.contains(device) {
            scannedDevices.append(device)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        manualDisconnect = false
        state = .connecting
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        connectTimer?.invalidate()
        connectTimer = nil
        lastError = "连接失败，请确保电子秤在周围并且处于开机状态"
        state = .disconnected
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        // 对应 Android 端 bluetoothCommunicationException 回调
        connectTimer?.invalidate()
        connectTimer = nil
        connectedDevice = nil
        if manualDisconnect {
            manualDisconnect = false
        } else {
            lastError = "电子秤已断开"
        }
        state = .disconnected
    }
}

// MARK: - CBPeripheralDelegate

extension BluetoothScaleManager: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else {
            let message = "服务发现失败: \(error!.localizedDescription)"
            disconnect()
            lastError = message
            return
        }
        guard let services = peripheral.services else { return }

        // 优先匹配指定 Service UUID
        if let preferredServiceUUID = preferredServiceUUID,
           let target = services.first(where: {
               $0.uuid.uuidString.uppercased().contains(preferredServiceUUID.uppercased())
           }) {
            peripheral.discoverCharacteristics(nil, for: target)
            return
        }
        // 否则逐个发现所有服务的特征
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let characteristics = service.characteristics else { return }

        // 优先匹配指定 Notify 特征
        if let preferredNotifyUUID = preferredNotifyUUID,
           let target = characteristics.first(where: {
               $0.uuid.uuidString.uppercased().contains(preferredNotifyUUID.uppercased())
           }) {
            subscribeIfPossible(target)
            return
        }
        // 否则订阅第一个支持 Notify 的特征
        for characteristic in characteristics where characteristic.properties.contains(.notify) {
            subscribeIfPossible(characteristic)
        }
    }

    private func subscribeIfPossible(_ characteristic: CBCharacteristic) {
        guard let peripheral = peripheral else { return }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let error = error {
            let message = "电子秤数据订阅失败: \(error.localizedDescription)"
            disconnect()
            lastError = message
            return
        }
        if characteristic.isNotifying {
            connectTimer?.invalidate()
            connectTimer = nil
            connectedDevice = ScaleDevice(id: peripheral.identifier,
                                          name: peripheral.name ?? "电子秤",
                                          rssi: nil)
            state = .connected
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        // 对应 Android 端 deviceReviceData
        lastHexData = byteArrayToHexString(value)
    }
}
