import SwiftUI

/// 扫码模式（统一 fullScreenCover 入口，避免 iOS 15 多 fullScreenCover 的呈现异常）
enum ScanMode: String, Identifiable {
    case withScale      // 连接电子秤模式
    case withoutScale   // 无电子秤模式
    var id: String { rawValue }
}

/// 主页，对应 Android 端 MainActivity（已去除账号登录，启动即进入本页）
/// 功能：连接/断开电子秤、进入扫码称重、查看历史记录
struct MainView: View {
    @ObservedObject private var bluetooth = BluetoothScaleManager.shared
    @ObservedObject private var toast = ToastCenter.shared

    @State private var showScanList = false
    @State private var scanMode: ScanMode?
    @State private var showSettings = false
    @State private var showExpiryAlert = false

    private var isConnected: Bool {
        bluetooth.state == .connected
    }

    var body: some View {
        NavigationView {
            Group {
                if AppExpiry.isExpired() {
                    // 应用过期占位（对应 Android 端过期弹窗退出）
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 44))
                            .foregroundColor(.orange)
                        Text("软件已过期，请联系开发者")
                            .font(.system(size: 16, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        // 连接状态卡片
                        connectionCard
                            .padding(.horizontal, 20)
                            .padding(.top, 16)

                        // 功能入口
                        VStack(spacing: 16) {
                            scanButton
                            noScaleButton
                            historyButton
                            settingsButton
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 28)

                        Spacer()
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("扫码称重")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showScanList) {
                ScaleScanListView()
            }
            .fullScreenCover(item: $scanMode) { mode in
                ScanWeighView(withoutScale: mode == .withoutScale)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .onAppear {
                if AppExpiry.isExpired() {
                    showExpiryAlert = true
                }
            }
            .alert("提示", isPresented: $showExpiryAlert) {
                Button("退出应用", role: .destructive) {
                    exit(0)
                }
            } message: {
                Text("软件已过期，请联系开发者")
            }
            .onChange(of: bluetooth.state) { newState in
                if newState == .disconnected && bluetooth.lastError != nil {
                    // 连接中断时提示（对应 Android 端电子秤已断开；文案与扫码页断开弹窗保持一致）
                    let message = bluetooth.lastError == "电子秤已断开"
                        ? "蓝牙已断开请重新连接"
                        : (bluetooth.lastError ?? "连接已断开")
                    toast.show(message)
                }
            }
        }
    }

    // MARK: - 连接状态卡片

    private var connectionCard: some View {
        VStack(spacing: 12) {
            // 连接状态标签（居中）：已连接 = 绿色，未连接 = 红色
            Text(isConnected ? "已连接" : "未连接")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(isConnected ? Color.green : Color.red)
                .frame(maxWidth: .infinity)

            if isConnected, let device = bluetooth.connectedDevice {
                Text("电子秤名称:\(device.name)")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                Text("ID:\(device.id.uuidString.prefix(8))")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            } else if bluetooth.state == .connecting {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("连接中...")
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
            }

            // 连接 / 断开按钮（对应 Android 端 tvConnect）
            Button(action: handleConnectButton) {
                Text(isConnected ? "断开电子秤" : "连接电子秤")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(isConnected ? Color.red : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isConnected ? Color.red.opacity(0.12) : Color.blue)
                    )
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    // MARK: - 功能按钮

    private var scanButton: some View {
        Button {
            if isConnected {
                scanMode = .withScale
            } else {
                toast.show("请先连接电子秤")
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 22))
                Text("扫码称重")
                    .font(.system(size: 17, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(.primary)
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }

    private var historyButton: some View {
        NavigationLink {
            HistoryView()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 22))
                Text("历史记录")
                    .font(.system(size: 17, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(.primary)
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }

    /// 无电子秤扫码（对应 Android 端无电子秤模式，重量使用锁定值）
    private var noScaleButton: some View {
        Button {
            scanMode = .withoutScale
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "barcode.viewfinder")
                    .font(.system(size: 22))
                Text("无电子秤扫码")
                    .font(.system(size: 17, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(.primary)
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }

    /// 设置（左右锁定重量）
    private var settingsButton: some View {
        Button {
            showSettings = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "gearshape")
                    .font(.system(size: 22))
                Text("设置")
                    .font(.system(size: 17, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(.primary)
            .padding(18)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }

    // MARK: - 动作

    private func handleConnectButton() {
        if isConnected {
            bluetooth.disconnect()
            toast.show("断开连接")
        } else {
            showScanList = true
        }
    }
}

/// 电子秤扫描列表（对应 Android 端 showListDialog 的已配对设备列表）
struct ScaleScanListView: View {
    @ObservedObject private var bluetooth = BluetoothScaleManager.shared
    @ObservedObject private var toast = ToastCenter.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if bluetooth.scannedDevices.isEmpty {
                    VStack(spacing: 12) {
                        if bluetooth.state == .scanning {
                            ProgressView()
                            Text("正在搜索 FAYA / JNT 电子秤...")
                                .font(.system(size: 14))
                                .foregroundColor(.secondary)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                                .font(.system(size: 40))
                                .foregroundColor(.secondary)
                            Text("未发现电子秤")
                                .font(.system(size: 15))
                                .foregroundColor(.secondary)
                            Text("请确保电子秤已开机且靠近手机")
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                    }
                } else {
                    List(bluetooth.scannedDevices) { device in
                        Button {
                            bluetooth.connect(to: device)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(device.name)
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundColor(.primary)
                                    Text("ID:\(device.id.uuidString.prefix(8))")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if let rssi = device.rssi {
                                    Text("\(rssi.intValue) dBm")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("选择电子秤")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        bluetooth.startScan()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .onAppear {
            bluetooth.startScan()
        }
        .onDisappear {
            bluetooth.stopScan()
        }
        .onChange(of: bluetooth.state) { newState in
            if newState == .connected {
                dismiss()
                toast.show("连接成功！")
            } else if newState == .disconnected, let err = bluetooth.lastError {
                toast.show(err)
                // 消费掉错误，避免主页再次提示造成重复弹窗
                bluetooth.lastError = nil
            }
        }
        // sheet 模态内挂自己的 toast 层
        .toast()
    }
}

#Preview {
    MainView()
}
