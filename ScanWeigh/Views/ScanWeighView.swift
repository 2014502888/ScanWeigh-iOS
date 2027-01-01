import SwiftUI
import AVFoundation
import AudioToolbox
import UIKit
import CoreMedia
import QuartzCore
import Combine

/// 扫码称重页，对应 Android 端 MultiFormatScanActivity
/// 流程：实时读取电子秤重量（或锁定重量）→ 扫描 13 位条码 → 校验通过后保存入库 → 提示音 + 震动
/// 支持两种模式：
///   - withoutScale = false：连接电子秤模式，重量来自蓝牙实时数据
///   - withoutScale = true ：无电子秤模式，重量使用锁定值（手动 / 左边 / 右边三选一）
struct ScanWeighView: View {
    /// true = 无电子秤模式
    let withoutScale: Bool

    @ObservedObject private var bluetooth = BluetoothScaleManager.shared
    @ObservedObject private var toast = ToastCenter.shared
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    // 相机
    @State private var scanPaused = false
    @State private var cameraDenied = false
    @State private var torchOn = false

    // 重量
    @State private var weightText = "0"
    @State private var rawWeightKg = "0"

    // 临时列表（对应 Android mTempHistoricalDataList / codeSet / mCountedCodes）
    @State private var tempList: [HistoricalData] = []
    @State private var codeSet: Set<String> = []
    /// 计入「当前已扫 N 件」的单号集合（历史重复项进列表但不计入，对应 Android mCountedCodes）
    @State private var countedCodes: Set<String> = []

    // 蓝牙断开提示窗（对应 Android dialog_disconnect_scale：蓝底白字、返回/确定）
    @State private var showDisconnectDialog = false
    @State private var hasSeenConnected = false

    // 三个互斥锁定：手动输入 / 左边锁定 / 右边锁定
    @State private var manualLockEnabled = false
    @State private var manualLockGrams = 0
    @State private var leftLockEnabled = false
    @State private var rightLockEnabled = false
    @State private var showLockInput = false
    @State private var lockInputText = ""

    // 删除确认
    @State private var pendingDeleteItem: HistoricalData?
    @State private var showDeleteConfirm = false

    // 重量异常确定框（点确定才继续扫描）
    @State private var showWeightAlert = false
    // 扫码成功单号提示（放大 + 手电筒下方、重量上方显示）
    @State private var successToastText: String?
    @State private var successToastSeq = 0

    // 方案D：本次会话重复单号的醒目提醒
    // 当前高亮显示的重复单号（只保留最近一次识别的重复，识别到新重复会替换旧的）
    @State private var duplicateHighlightCode: String?
    // 列表顶部「单号已重复」横幅文字（3 秒自动消失）
    @State private var duplicateBannerText: String?
    @State private var duplicateBannerSeq = 0
    // 重复单号所在行的滚动定位目标（仅当重复单号发生切换时滚动一次）
    @State private var duplicateScrollTarget: Int64?

    private static let speechSynthesizer = AVSpeechSynthesizer()

    /// "成功"提示音播放器（缓存，避免重复加载）
    @State private var successPlayer: AVAudioPlayer?

    /// "重复"提示音播放器（缓存，避免重复加载）
    @State private var repeatPlayer: AVAudioPlayer?

    /// 临时列表项唯一 id 计数器（ForEach 按 id 去重，必须保证每次新建条目 id 不同，否则列表只显示 1 条）
    private static var tempIdCounter: Int64 = 0
    private static func nextTempId() -> Int64 {
        tempIdCounter += 1
        return tempIdCounter
    }

    /// 当前生效的锁定重量（克）；nil = 未锁定
    private var activeLockGrams: Int? {
        if manualLockEnabled { return manualLockGrams }
        if leftLockEnabled { return settings.leftLockGrams }
        if rightLockEnabled { return settings.rightLockGrams }
        return nil
    }

    var body: some View {
        ZStack {
            // 黑色背景：相机只显示在扫描框内，框外全黑
            Color.appBackground
                .ignoresSafeArea()

            VStack {
                topBar
                // 扫码框置顶并整体下移 50pt
                scanFrame
                    .padding(.top, 50)
                tempListPanel
                cameraQuickSwitchBar
                Spacer()
                // 扫码成功单号提示（位于手电筒上方，弹窗时不会挤动手电筒按钮）
                Group {
                    if let msg = successToastText {
                        Text(msg)
                            .font(.system(size: 18, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color(red: 0.298, green: 0.686, blue: 0.314))) // #4CAF50 扫码成功绿色
                            .transition(.opacity)
                    }
                }
                .frame(height: 44)
                .animation(.easeInOut(duration: 0.2), value: successToastText)
                // 手电筒（位于成功单号提示下方、重量上方）
                flashlightButton
                weightDisplay
                bottomPanel
            }
        }
        // 扫码页强制深色外观：系统浅色模式下也与深色模式保持一致的黑色界面（黑底白字 + 深色面板）
        // 所有 app* 动态色与系统色（primary/secondary 等）都会按深色模式取值，且仅作用于本 fullScreenCover
        .preferredColorScheme(.dark)
        .navigationBarBackButtonHidden(true)
        .alert("相机权限", isPresented: $cameraDenied) {
            Button("去设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请在设置中允许使用相机，否则无法扫码")
        }
        .alert("删除记录", isPresented: $showDeleteConfirm) {
            Button("确定", role: .destructive) {
                if let item = pendingDeleteItem {
                    deleteTempItem(item)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("确定删除该扫描记录吗？")
        }
        .alert("重量异常", isPresented: $showWeightAlert) {
            Button("确定") {
                // 用户确认后恢复扫描
                resumeScanAfterDelay()
            }
        } message: {
            Text("当前重量异常，请检查电子秤")
        }
        .overlay {
            if showLockInput {
                lockInputOverlay
            }
            if showDisconnectDialog {
                disconnectDialogOverlay
            }
        }
        .onDisappear {
            turnOffTorch()
        }
        .onAppear {
            if withoutScale {
                // 无电子秤模式：默认开启第一个固定重量（左侧固定重量），重量直接显示该锁定值
                leftLockEnabled = true
                manualLockEnabled = false
                rightLockEnabled = false
                updateWeightDisplay()
            } else {
                // 蓝牙数据监听：对应 Android initWeightDataCallBack
                rawWeightKg = WeightParser.parseWeight(fromHex: bluetooth.lastHexData)
                updateWeightDisplay()
                if bluetooth.state == .connected { hasSeenConnected = true }
            }
        }
        .onReceive(bluetooth.$lastHexData) { hex in
            guard !withoutScale else { return }
            rawWeightKg = WeightParser.parseWeight(fromHex: hex)
            updateWeightDisplay()
        }
        .onReceive(bluetooth.$state) { state in
            guard !withoutScale else { return }
            if state == .connected {
                hasSeenConnected = true
            } else if state != .connecting && state != .connected {
                // 断开后清空旧重量，避免未设锁定时继续用断开前重量入库
                rawWeightKg = "0"
                // 对应 Android bluetoothCommunicationException → 显示蓝底白字断开提示窗
                if hasSeenConnected {
                    showDisconnectDialog = true
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            // 相机进后台会自动关手电筒，同步页面按钮状态
            torchOn = false
        }
        // fullScreenCover 模态内挂自己的 toast 层（iOS 15 根视图 toast 会被模态盖住）
        .toast()
    }

    // MARK: - 扫描框（相机只在框内显示，框外黑色背景）

    private var scanFrame: some View {
        CameraScannerView(isPaused: scanPaused || showDisconnectDialog,
                          settings: settings,
                          onResult: handleScanResult,
                          onDenied: { cameraDenied = true },
                          onError: { message in toast.show(message) })
            // 宽度撑满屏幕（自适应机型：iPhone 6s 375pt ~ iPhone 17 Pro Max 440pt），高度保持 150
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.blue.opacity(0.9), lineWidth: 2.5)
                    .allowsHitTesting(false)
            )
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 34))
                        .foregroundColor(Color.blue.opacity(0.7))
                    Text("将快递码放入框内，即可自动扫描")
                        .font(.system(size: 13))
                        .foregroundColor(Color.appForeground)
                        .shadow(color: .black.opacity(0.8), radius: 2)
                }
                .allowsHitTesting(false)
            )
    }

    // MARK: - 手电筒按钮（扫描框下方，黑暗场所补光）

    private var flashlightButton: some View {
        Button {
            toggleTorch()
        } label: {
            ZStack {
                Image(systemName: "flashlight.off.fill")
                    .font(.system(size: 22))
                    .foregroundColor(Color.appForeground)
                    .offset(y: torchOn ? 3 : 0)
                if torchOn {
                    // 开启时在图标上方显示 iOS 风格的三道光束（不再把整个图标染黄）
                    HStack(alignment: .bottom, spacing: 3) {
                        Capsule()
                            .fill(Color.appForeground)
                            .frame(width: 2, height: 6)
                            .rotationEffect(.degrees(-28))
                        Capsule()
                            .fill(Color.appForeground)
                            .frame(width: 2, height: 8)
                        Capsule()
                            .fill(Color.appForeground)
                            .frame(width: 2, height: 6)
                            .rotationEffect(.degrees(28))
                    }
                    .offset(y: -17)
                    .transition(.opacity)
                }
            }
            .frame(width: 48, height: 48)
            .background(Circle().fill(Color.appPanel))
            .animation(.easeInOut(duration: 0.15), value: torchOn)
        }
    }

    /// 开关闪光灯（对应 Android 端手电筒功能）
    private func toggleTorch() {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            toast.show("此设备不支持手电筒")
            return
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = torchOn ? .off : .on
            device.unlockForConfiguration()
            torchOn.toggle()
        } catch {
            toast.show("手电筒开启失败")
        }
    }

    /// 退出扫码页时关闭闪光灯，避免残留常亮
    private func turnOffTorch() {
        guard torchOn, let device = AVCaptureDevice.default(for: .video) else { return }
        try? device.lockForConfiguration()
        device.torchMode = .off
        device.unlockForConfiguration()
        torchOn = false
    }

    // MARK: - 顶部栏

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(Color.appForeground)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.appPanelLight))
            }

            Spacer()

            // 中间标题（居中）：无秤 = 无电子秤模式；有秤 = 扫码称重
            Text(withoutScale ? "无电子秤模式" : "扫码称重")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Color.appForeground)

            Spacer()

            // 右侧对称占位（保持标题居中）
            Color.clear.frame(width: 40, height: 40)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    // MARK: - 重量显示
    private var weightDisplay: some View {
        // kg 与重量同行显示（如 0.950 kg），数字与 kg 同字号（20）同浅色（secondary）
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(weightText)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.secondary)
                .monospacedDigit()
            if weightText != "- - -" {
                Text("kg")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 28)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.appPanel))
        .padding(.bottom, 10)
    }

    // MARK: - 扫描记录面板（顶部栏下方，不限数量，最新单号在最底部）

    private var tempListPanel: some View {
        VStack(spacing: 6) {
            // 标题行：正常显示「当前已扫 X 件」；重复时临时替换为橙色重复横幅，3 秒后恢复
            Group {
                if let msg = duplicateBannerText {
                    Text(msg)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(red: 1.0, green: 0.596, blue: 0.0))) // #FF9800 重复橙色横幅
                } else {
                    Text("当前已扫 \(countedCodes.count) 件")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color.appForeground)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .padding(.top, 8)
            .animation(.easeInOut(duration: 0.2), value: duplicateBannerText)

            if tempList.isEmpty {
                Text("扫描后记录将显示在这里")
                    .font(.system(size: 13))
                    .foregroundColor(Color.appForegroundSecondary)
                    .frame(maxWidth: .infinity)
                    // 空态也占满 5 条记录的高度，避免首次进入时快捷开关位置偏高、扫码成功后才跳下来
                    .frame(height: 164)
            } else {
                // 不限数量，可滚动查看全部；当前视口固定显示 5 条高度，最新单号在底部（由下往上更新）
                // ScrollViewReader：新增单号后自动滚到底部，保证最新记录始终可见
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(tempList) { item in
                                HStack(spacing: 8) {
                                    Text(item.code)
                                        .font(.system(size: 16, weight: .medium, design: .monospaced))
                                        .foregroundColor(Color.appForeground)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(item.weight) g")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                    Button {
                                        pendingDeleteItem = item
                                        showDeleteConfirm = true
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13))  // 删除图标字号 +2
                                            .foregroundColor(.red)
                                    }
                                    .padding(.leading, 4)
                                }
                                .overlay(alignment: .center) {
                                    // 重复单号标签：悬浮叠加在行正中间，不占布局空间（对应 Android #F1A33B 白字「⚠ 重复⚠」）
                                    if duplicateHighlightCode == item.code {
                                        Text("⚠ 重复⚠")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 1)
                                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(red: 0.945, green: 0.639, blue: 0.231))) // #F1A33B
                                            .transition(.opacity)
                                    }
                                }
                                .animation(.easeInOut(duration: 0.2), value: duplicateHighlightCode)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(duplicateHighlightCode == item.code
                                            ? Color(red: 0.263, green: 0.176, blue: 0.047) // #432D0C 暗橙棕高亮
                                            : Color.appPanelLight)
                                .cornerRadius(duplicateHighlightCode == item.code ? 24 : 8)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                    }
                    // 固定只显示 5 条的高度（实测 5 行内容高约 161.5pt、第 6 行从约 165.5pt 开始；
                    // 164pt 刚好完整显示 5 条且不露出第 6 条，更多记录可滚动查看）
                    .frame(height: 164)
                    // 记录数变化（新增/删除）后自动滚到最底部，显示最新单号
                    .onChange(of: tempList.count) { _ in
                        guard let last = tempList.last else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                    // 方案D：重复单号 → 自动滚动到该行（居中显示便于定位）
                    .onChange(of: duplicateScrollTarget) { id in
                        guard let id = id else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }

                }
            }
        }
        .padding(.bottom, 8)
        .background(Color.appPanelLight)
        .cornerRadius(12)
        .padding(.horizontal, 12)
    }

    // MARK: - 相机快捷开关（对应 Android 相机页手电筒上方的 对焦 / 全屏 / 反光，另补 远景）
    // 四等分列自适应：每列等宽、文字在上开关在下，窄屏也不会挤掉

    private var cameraQuickSwitchBar: some View {
        HStack(alignment: .top, spacing: 0) {
            quickCameraToggle("对焦", isOn: $settings.autoFocusEnabled)
            quickCameraToggle("全屏", isOn: $settings.highSensitivity)
            quickCameraToggle("远景", isOn: $settings.smallCodeZoom)
            quickCameraToggle("反光", isOn: $settings.hardLightMode)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private func quickCameraToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.appForeground)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.blue)
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 锁定重量输入弹窗（自定义 overlay，确保键盘可输入）

    private var lockInputOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { showLockInput = false }

            VStack(spacing: 16) {
                Text("请输入锁定重量 (g)")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color.appForeground)

                TextField("如 800", text: $lockInputText)
                    .keyboardType(.numberPad)
                    .font(.system(size: 16))
                    .foregroundColor(Color.appForeground)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.gray.opacity(0.5), lineWidth: 1))

                HStack(spacing: 12) {
                    Button("取消") { showLockInput = false }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.gray)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.gray.opacity(0.15)))

                    Button("确定") { confirmLock() }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(Color.appForeground)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.blue))
                }
            }
            .padding(22)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.appPanel))
            .padding(.horizontal, 36)
        }
    }

    // MARK: - 蓝牙断开提示窗（对应 Android dialog_disconnect_scale：蓝底白字、返回/确定）

    private var disconnectDialogOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    Text("蓝牙已断开请重新连接")
                        .font(.system(size: 17, weight: .bold))
                    Text("请设置重量后继续扫码")
                        .font(.system(size: 17))
                }
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, 24)

                HStack(spacing: 12) {
                    Button {
                        showDisconnectDialog = false
                        dismiss()
                    } label: {
                        Text("返回")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(RoundedRectangle(cornerRadius: 24).fill(Color(red: 0.082, green: 0.396, blue: 0.753))) // #1565C0
                    }
                    .buttonStyle(.plain)

                    Button {
                        showDisconnectDialog = false
                        if activeLockGrams == nil {
                            rawWeightKg = "0"
                            weightText = "- - -"
                        } else {
                            updateWeightDisplay()
                        }
                    } label: {
                        Text("确定")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(RoundedRectangle(cornerRadius: 24).fill(Color(red: 0.082, green: 0.396, blue: 0.753))) // #1565C0
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.bottom, 24)
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.129, green: 0.588, blue: 0.953))) // #2196F3
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 36)
        }
    }

    // MARK: - 底部面板

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            // 第一行：重量锁定（居中，声音/震动已移至设置页）
            HStack(spacing: 12) {
                Spacer()

                // 手动重量锁定：开关打开 → 弹输入框设置克数；关闭 → 解锁
                Toggle("重量锁定", isOn: Binding(
                    get: { manualLockEnabled },
                    set: { on in
                        if on {
                            lockInputText = manualLockGrams > 0 ? "\(manualLockGrams)" : ""
                            showLockInput = true
                        } else {
                            manualLockEnabled = false
                            updateWeightDisplay()
                        }
                    }
                ))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.appForeground)
                .toggleStyle(.switch)
                .tint(.blue)
                .fixedSize()

                Spacer()
            }
            .padding(.horizontal, 16)

            // 第二行：固定重量（原左边锁定，居中单行）
            HStack(spacing: 12) {
                Spacer()

                Toggle("固定重量", isOn: Binding(
                    get: { leftLockEnabled },
                    set: { on in
                        if on {
                            leftLockEnabled = true
                            manualLockEnabled = false
                            rightLockEnabled = false
                            updateWeightDisplay()
                        } else {
                            leftLockEnabled = false
                            updateWeightDisplay()
                        }
                    }
                ))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.appForeground)
                .toggleStyle(.switch)
                .tint(.blue)
                .fixedSize()

                Spacer()
            }
            .padding(.horizontal, 16)

            // 第三行：固定重量（原右边锁定，居中单行）
            HStack(spacing: 12) {
                Spacer()

                Toggle("固定重量", isOn: Binding(
                    get: { rightLockEnabled },
                    set: { on in
                        if on {
                            rightLockEnabled = true
                            manualLockEnabled = false
                            leftLockEnabled = false
                            updateWeightDisplay()
                        } else {
                            rightLockEnabled = false
                            updateWeightDisplay()
                        }
                    }
                ))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.appForeground)
                .toggleStyle(.switch)
                .tint(.blue)
                .fixedSize()

                Spacer()
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
        .background(LinearGradient(colors: [.clear, Color.appPanelLight],
                                   startPoint: .top, endPoint: .bottom))
    }

    // MARK: - 逻辑（对应 Android 端同名逻辑）

    private func updateWeightDisplay() {
        if let g = activeLockGrams {
            weightText = String(format: "%.3f", Double(g) / 1000.0)
        } else if withoutScale {
            weightText = "0"
        } else {
            weightText = rawWeightKg
        }
    }

    private func confirmLock() {
        let text = lockInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.allSatisfy({ $0.isNumber }), let value = Int(text), value > 0 else {
            toast.show("请输入正整数")
            return
        }
        manualLockGrams = value
        manualLockEnabled = true
        leftLockEnabled = false
        rightLockEnabled = false
        showLockInput = false
        updateWeightDisplay()
    }

    /// 扫码结果回调（对应 Android onScanResultCallback）
    private func handleScanResult(_ code: String) {
        guard !scanPaused, !showDisconnectDialog else { return }
        scanPaused = true

        // 条件校验：13 位、全数字、1/8/9 开头（对应 Android isValidCode）
        // 不符合规则：静默无效（不弹窗、不提示、不入库），直接恢复扫描
        guard WeightParser.isValidCode(code) else {
            resumeScanAfterDelay()
            return
        }

        // ① 本次会话已扫过 → 不记录不入库，仅视觉提醒 + 重复提示音 + 震动（对应 Android handleDuplicate）
        if codeSet.contains(code) {
            playRepeatFeedback()
            markDuplicate(code)
            resumeScanAfterDelay()
            return
        }

        // 重量检查（优先于历史重复判断）：
        // 重量为 0、负数或解析失败（有秤模式）、无秤模式未锁定 → 弹确定框「重量异常」，点确定才恢复扫描
        let weightGrams: String
        if let g = activeLockGrams {
            weightGrams = "\(g)"
        } else if withoutScale {
            speak("重量异常")
            if settings.vibrationEnabled {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
            showWeightAlert = true
            return
        } else if bluetooth.state == .connected,
                  let kg = Double(rawWeightKg), kg > 0 {
            weightGrams = "\(Int((kg * 1000).rounded()))"
        } else {
            speak("重量异常")
            if settings.vibrationEnabled {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
            showWeightAlert = true
            return
        }

        // ② 历史记录中已存在（之前入库过）→ 重复提示音 + 震动，并把旧记录显示到列表但计入 0（对应 Android）
        if let old = DatabaseService.shared.fetchByCode(code) {
            playRepeatFeedback()
            addItemIfNotDuplicate(old, countIt: false)
            markDuplicate(code)
            resumeScanAfterDelay()
            return
        }

        let now = Date()
        let item = HistoricalData(
            id: Self.nextTempId(),
            code: code,
            weight: weightGrams,
            date: Self.dateFormatter.string(from: now),
            time: Self.timeFormatter.string(from: now)
        )

        // 入库（对应 mHistoricalDataDao.insert，IGNORE 冲突）
        if DatabaseService.shared.insert(code: item.code, weight: item.weight,
                                         date: item.date, time: item.time) {
            addItemIfNotDuplicate(item, countIt: true)
            showSuccessToast(code)
            playSuccessFeedback()
        }

        resumeScanAfterDelay()
    }

    private func resumeScanAfterDelay() {
        // 用 DispatchQueue 延迟复位（比 Task.sleep 可靠，修复 iOS 15 上扫码冷却锁卡死导致只有第一条生效的问题）
        // 冷却时间取设置「扫码间隔」0.5 / 1 / 2 秒（对应 Android getScanCooldownMs）
        let delay = Double(settings.scanCooldownMs) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            self.scanPaused = false
        }
    }

    /// 显示扫码成功单号提示（绿色放大版，3 秒后自动消失；与重复横幅互斥）
    /// 停留期间扫到新单号会直接顶掉旧单号，并重新停留 3 秒
    private func showSuccessToast(_ text: String) {
        duplicateBannerText = nil
        successToastText = text
        successToastSeq += 1
        let seq = successToastSeq
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            if self.successToastSeq == seq {
                self.successToastText = nil
            }
        }
    }

    /// 对应 Android addItemIfNotDuplicate：最新单号追加到底部，不限数量
    /// countIt=false：重复项也显示到列表，但不计入「当前已扫 N 件」
    private func addItemIfNotDuplicate(_ item: HistoricalData, countIt: Bool = true) {
        guard codeSet.insert(item.code).inserted else { return }
        if countIt {
            countedCodes.insert(item.code)
        }
        // 临时列表使用自增展示 id，避免历史记录数据库 id 与会话内临时 id 冲突
        var displayItem = item
        displayItem.id = Self.nextTempId()
        tempList.append(displayItem)
    }

    /// 删除临时记录（对应 Android 列表删除），同时清理导出折叠里的单号残留
    private func deleteTempItem(_ item: HistoricalData) {
        DatabaseService.shared.deleteCodeEverywhere(item.code)
        tempList.removeAll { $0.code == item.code }
        codeSet.remove(item.code)
        countedCodes.remove(item.code)
        if duplicateHighlightCode == item.code { duplicateHighlightCode = nil }
        toast.show("删除成功")
    }

    /// 重复扫码反馈：重复提示音 + 震动
    private func playRepeatFeedback() {
        playRepeatSound()
        if settings.vibrationEnabled {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }

    /// 重复横幅（橙色，3 秒后消失；与成功绿色横幅互斥）
    private func showDupBanner(_ code: String) {
        successToastText = nil
        let banner = "⚠ 单号 \(code) 已重复"
        duplicateBannerText = banner
        duplicateBannerSeq += 1
        let seq = duplicateBannerSeq
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            if self.duplicateBannerSeq == seq {
                self.duplicateBannerText = nil
            }
        }
    }

    /// 方案D：本次会话重复单号的醒目提醒（对应 Android highlightDuplicateRow + showDupBanner）
    /// 记录行标「⚠ 重复⚠」+ 暗橙棕高亮 + 自动滚动到该行 + 顶部橙色横幅提示哪个单号
    private func markDuplicate(_ code: String) {
        // 只高亮最近一次识别的重复单号：新重复替换旧重复，之前的高亮自动取消
        // 同一单号连续重复：只刷新横幅，不重新滚动（避免记录行反复滚动抖动）
        let isNewDuplicate = duplicateHighlightCode != code
        duplicateHighlightCode = code
        // 滚动定位到该行：仅当重复单号发生切换时滚动一次（先清 nil 再异步置 id）
        if isNewDuplicate, let item = tempList.first(where: { $0.code == code }) {
            duplicateScrollTarget = nil
            DispatchQueue.main.async {
                duplicateScrollTarget = item.id
            }
        }
        showDupBanner(code)
    }

    private func speak(_ text: String) {
        guard settings.soundEnabled else { return }
        activateAudioSession()
        // 打断上次播报，确保每次扫码都有声音（修复「只有第一次有声音」问题）
        Self.speechSynthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = 0.5
        Self.speechSynthesizer.speak(utterance)
    }

    /// 扫码成功反馈：播放「成功」提示音（替代原蜂鸣/语音播报）+ 震动
    private func playSuccessFeedback() {
        if settings.soundEnabled {
            playSuccessSound()
        }
        if settings.vibrationEnabled {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }

    /// 播放「成功」两字提示音（打包在 App 资源 success.wav）
    private func playSuccessSound() {
        guard settings.soundEnabled else { return }
        activateAudioSession()
        if successPlayer == nil {
            guard let url = Bundle.main.url(forResource: "success", withExtension: "wav") else { return }
            successPlayer = try? AVAudioPlayer(contentsOf: url)
            successPlayer?.prepareToPlay()
        }
        successPlayer?.currentTime = 0
        successPlayer?.play()
    }

    /// 播放「重复」两字提示音（与「成功」同款 wav 提示音，替代原 TTS 语音播报）
    private func playRepeatSound() {
        guard settings.soundEnabled else { return }
        activateAudioSession()
        if repeatPlayer == nil {
            guard let url = Bundle.main.url(forResource: "repeat", withExtension: "wav") else { return }
            repeatPlayer = try? AVAudioPlayer(contentsOf: url)
            repeatPlayer?.prepareToPlay()
        }
        repeatPlayer?.currentTime = 0
        repeatPlayer?.play()
    }

    /// 激活音频会话（playback 类别 + 混音，确保静音模式下提示音/语音也能播报）
    private func activateAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { }
    }

    // MARK: - 日期格式化（与 Android 一致：date yyyy-M-d，time 完整）

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-M-d"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}

// MARK: - 相机扫码（AVFoundation + zxing-cpp，对应 ZXing MultiFormatAnalyzer）

/// 相机预览容器
final class ScannerPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

/// SwiftUI 包装的相机扫码视图
struct CameraScannerView: UIViewRepresentable {
    /// 是否暂停识别（扫码成功后的冷却 / 断开弹窗）
    let isPaused: Bool
    /// 设置（摄像头设置变化时由 SwiftUI 触发 updateUIView 应用）
    let settings: AppSettings
    let onResult: (String) -> Void
    let onDenied: () -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ScannerPreviewView {
        let view = ScannerPreviewView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.configure(view: view)
        // 单击画面：自动对焦开关开 → 在点击点触发一次对焦；关 → 临时对焦一次后重新锁定
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        // 双指捏合缩放
        let pinch = UIPinchGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pinch)
        return view
    }

    func updateUIView(_ uiView: ScannerPreviewView, context: Context) {
        context.coordinator.update(paused: isPaused, settings: settings)
    }

    static func dismantleUIView(_ uiView: ScannerPreviewView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
        private let parent: CameraScannerView
        private let session = AVCaptureSession()
        private let videoOutput = AVCaptureVideoDataOutput()
        private let sessionQueue = DispatchQueue(label: "com.scanweigh.camera.session")
        private let analysisQueue = DispatchQueue(label: "com.scanweigh.scan.analysis")
        private let stateLock = NSLock()

        private let analyzer = Code128Analyzer(bandHeight: 720, fullFallbackEnabled: true)
        private weak var previewView: ScannerPreviewView?
        private weak var previewLayer: AVCaptureVideoPreviewLayer?
        private var videoDevice: AVCaptureDevice?

        // 状态（由 stateLock 保护的部分在锁内访问）
        private var started = false
        private var tornDown = false
        private var currentPaused = false
        private var awaitingResume = false

        // 以下状态仅在主线程访问
        private var appliedSmallCodeZoom: Bool?
        private var appliedHardLight: Bool?
        private var appliedAutoFocusEnabled: Bool?
        private var autoFocusTriggerInFlight = false
        private var focusRestoreWork: DispatchWorkItem?

        // 以下状态仅在 analysisQueue 访问（初始化在 class 上，避免重复创建）
        private var failSince: CFTimeInterval = 0
        private var lastAutoFocusTrigger: CFTimeInterval = 0

        private var backgroundObserver: NSObjectProtocol?
        private var foregroundObserver: NSObjectProtocol?

        private var settings: AppSettings { parent.settings }

        init(_ parent: CameraScannerView) {
            self.parent = parent
            super.init()
        }

        // MARK: - 配置 / 生命周期

        func configure(view: ScannerPreviewView) {
            previewView = view
            previewLayer = view.previewLayer
            view.previewLayer.session = session
            updatePreviewOrientation(layer: view.previewLayer)
            registerAppLifecycleObservers()

            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                setupAndStart()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted {
                            self?.setupAndStart()
                        } else {
                            self?.parent.onDenied()
                        }
                    }
                }
            default:
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onDenied()
                }
            }
        }

        private func notifySetupError(_ message: String) {
            DispatchQueue.main.async { [weak self] in
                self?.parent.onError(message)
            }
        }

        private func setupAndStart() {
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.stateLock.lock()
                if self.started || self.tornDown {
                    self.stateLock.unlock()
                    return
                }
                self.stateLock.unlock()

                self.session.beginConfiguration()
                self.session.sessionPreset = .high
                // 清理上次失败遗留的输入/输出，保证可重试
                for input in self.session.inputs {
                    self.session.removeInput(input)
                }
                for output in self.session.outputs {
                    self.session.removeOutput(output)
                }

                let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                    ?? AVCaptureDevice.default(for: .video)
                guard let device = device,
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    self.notifySetupError("相机启动失败，请检查相机权限后重试")
                    return
                }
                self.session.addInput(input)

                // 420f（FullRange 双平面 YUV）：plane 0 即 8 位灰度，直接喂给 Code128 分析器
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
                ]
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                guard self.session.canAddOutput(self.videoOutput) else {
                    self.session.commitConfiguration()
                    self.notifySetupError("相机启动失败，请检查相机权限后重试")
                    return
                }
                self.session.addOutput(self.videoOutput)
                if let connection = self.videoOutput.connection(with: .video),
                   connection.isVideoOrientationSupported {
                    connection.videoOrientation = .portrait
                }
                self.videoOutput.setSampleBufferDelegate(self, queue: self.analysisQueue)

                self.session.commitConfiguration()

                // 初始对焦 / 变焦 / 曝光（对应 Android 相机就绪后 applyFocusMode / applySmallCodeZoom / applyHardLightExposure）
                self.applyInitialConfiguration(device: device)

                self.stateLock.lock()
                let alive = !self.tornDown
                if alive {
                    self.started = true
                }
                self.stateLock.unlock()
                if alive {
                    self.session.startRunning()
                }

                DispatchQueue.main.async {
                    self.videoDevice = device
                    self.appliedSmallCodeZoom = self.settings.smallCodeZoom
                    self.appliedHardLight = self.settings.hardLightMode
                    self.appliedAutoFocusEnabled = self.settings.autoFocusEnabled
                    if let layer = self.previewLayer {
                        self.updatePreviewOrientation(layer: layer)
                    }
                }
            }
        }

        private func applyInitialConfiguration(device: AVCaptureDevice) {
            do {
                try device.lockForConfiguration()

                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                if device.isAutoFocusRangeRestrictionSupported {
                    device.autoFocusRangeRestriction = .none
                }

                // 自动对焦开关：开=连续自动对焦；关=先对焦一次后锁定（autoFocus 完成后系统自动锁定）
                if settings.autoFocusEnabled {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                } else {
                    if device.isFocusPointOfInterestSupported {
                        device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                    }
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                }

                applySmallCodeZoomLocked(device: device)
                applyHardLightExposureLocked(device: device)

                device.unlockForConfiguration()
            } catch {
                // 个别机型不支持时忽略，使用默认配置
            }
        }

        private func registerAppLifecycleObservers() {
            if isTornDown() || backgroundObserver != nil { return }
            backgroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.pauseSession()
            }
            foregroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.resumeSession()
            }
        }

        /// 进入后台：停止相机 session 并关闭闪光灯（最大省电），重置分析器失败状态
        private func pauseSession() {
            analysisQueue.async { [weak self] in
                self?.failSince = 0
                self?.lastAutoFocusTrigger = 0
                self?.analyzer.reset()
            }
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
            if let device = videoDevice, device.torchMode == .on {
                try? device.lockForConfiguration()
                device.torchMode = .off
                device.unlockForConfiguration()
            }
        }

        /// 回到前台：恢复相机 session；若之前初始化失败或刚授权相机则重新尝试启动
        private func resumeSession() {
            if isTornDown() { return }
            stateLock.lock()
            let needSetup = !started && !tornDown && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            stateLock.unlock()
            if needSetup {
                setupAndStart()
                return
            }
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.stateLock.lock()
                let ok = self.started && !self.tornDown
                self.stateLock.unlock()
                if ok && !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }

        func teardown() {
            stateLock.lock()
            tornDown = true
            stateLock.unlock()

            if let observer = backgroundObserver {
                NotificationCenter.default.removeObserver(observer)
                backgroundObserver = nil
            }
            if let observer = foregroundObserver {
                NotificationCenter.default.removeObserver(observer)
                foregroundObserver = nil
            }
            DispatchQueue.main.async { [weak self] in
                self?.focusRestoreWork?.cancel()
                self?.focusRestoreWork = nil
                self?.autoFocusTriggerInFlight = false
            }
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.videoOutput.setSampleBufferDelegate(nil, queue: nil)
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
        }

        private func isTornDown() -> Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return tornDown
        }

        private func shouldAnalyzeNow() -> Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return started && !tornDown && !currentPaused && !awaitingResume
        }

        func updatePreviewOrientation(layer: AVCaptureVideoPreviewLayer) {
            if let connection = layer.connection, connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
        }

        // MARK: - SwiftUI 更新入口

        func update(paused: Bool, settings: AppSettings) {
            // 暂停/恢复状态切换（主线程调用）
            stateLock.lock()
            let wasPaused = currentPaused
            let resumeNeeded = !paused && (wasPaused || awaitingResume)
            currentPaused = paused
            if !paused {
                awaitingResume = false
            }
            stateLock.unlock()

            applyRuntimeCameraSettingsIfNeeded()

            if resumeNeeded {
                // 对应 Android resumeScanAfterDelay：恢复分析 → 自动对焦开关开启时对中心触发一次自动对焦
                analysisQueue.async { [weak self] in
                    guard let self = self else { return }
                    self.failSince = 0
                    self.lastAutoFocusTrigger = 0
                    self.analyzer.reset()
                    if self.settings.autoFocusEnabled {
                        DispatchQueue.main.async {
                            self.triggerCenterAutoFocus(onPoint: nil)
                        }
                    }
                }
            }
        }

        /// 摄像头设置变化（2 倍变焦 / 强光压暗 / 自动对焦开关）实时应用到当前相机会话
        private func applyRuntimeCameraSettingsIfNeeded() {
            guard let device = videoDevice else { return }
            let zoomChanged = appliedSmallCodeZoom != settings.smallCodeZoom
            let lightChanged = appliedHardLight != settings.hardLightMode
            let afChanged = appliedAutoFocusEnabled != settings.autoFocusEnabled
            guard zoomChanged || lightChanged || afChanged else { return }

            do {
                try device.lockForConfiguration()
                if zoomChanged {
                    applySmallCodeZoomLocked(device: device)
                    appliedSmallCodeZoom = settings.smallCodeZoom
                }
                if lightChanged {
                    applyHardLightExposureLocked(device: device)
                    appliedHardLight = settings.hardLightMode
                }
                if afChanged {
                    focusRestoreWork?.cancel()
                    focusRestoreWork = nil
                    autoFocusTriggerInFlight = false
                    if settings.autoFocusEnabled {
                        if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        }
                    } else if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                    appliedAutoFocusEnabled = settings.autoFocusEnabled
                }
                device.unlockForConfiguration()
            } catch {}
        }

        private func applySmallCodeZoomLocked(device: AVCaptureDevice) {
            let maxZoom = max(1.0, min(device.activeFormat.videoMaxZoomFactor, 5.0))
            let target: CGFloat = settings.smallCodeZoom ? min(2.0, maxZoom) : 1.0
            device.videoZoomFactor = max(1.0, min(target, maxZoom))
        }

        private func applyHardLightExposureLocked(device: AVCaptureDevice) {
            let target: Float
            if settings.hardLightMode {
                // 对齐 Android：曝光补偿下限 * 0.6，压暗消除反光白斑；最多压到 -2.0 EV
                target = max(device.minExposureTargetBias * 0.6, -2.0)
            } else {
                target = 0
            }
            let clamped = min(max(target, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(clamped, completionHandler: nil)
        }

        // MARK: - 手势：单击对焦 / 捏合缩放

        /// 单击/双击预览画面都触发对焦（对应 Android handlePreviewTap）
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended,
                  let view = previewView,
                  let layer = previewLayer else { return }
            let layerPoint = gesture.location(in: view)
            let devicePoint = layer.captureDevicePointConverted(fromLayerPoint: layerPoint)
            triggerCenterAutoFocus(onPoint: devicePoint)
        }

        /// 双指缩放：1x ~ 5x
        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let device = videoDevice else { return }
            let maxZoom = max(1.0, min(device.activeFormat.videoMaxZoomFactor, 5.0))
            var factor = device.videoZoomFactor * gesture.scale
            factor = min(max(factor, 1.0), maxZoom)
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = factor
                device.unlockForConfiguration()
            } catch {}
            gesture.scale = 1.0
        }

        // MARK: - 自动对焦

        /// 触发一次对焦：
        /// - 自动对焦开：在指定点 startFocus（autoFocus）后恢复 continuousAutoFocus；
        /// - 自动对焦关：只做一次临时对焦，完成后系统自动锁定焦距。
        private func triggerCenterAutoFocus(onPoint point: CGPoint?) {
            guard !isTornDown(), let device = videoDevice else { return }
            let center = point ?? CGPoint(x: 0.5, y: 0.5)

            if settings.autoFocusEnabled {
                guard !autoFocusTriggerInFlight else { return }
                autoFocusTriggerInFlight = true
                do {
                    try device.lockForConfiguration()
                    if device.isFocusPointOfInterestSupported {
                        device.focusPointOfInterest = center
                    }
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    device.unlockForConfiguration()
                } catch {
                    autoFocusTriggerInFlight = false
                    return
                }
                // autoFocus 完成后恢复连续自动对焦；若中途关闭开关/离开页面由 cancel 兜底
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    self.autoFocusTriggerInFlight = false
                    guard !self.isTornDown(), self.settings.autoFocusEnabled, let d = self.videoDevice else { return }
                    do {
                        try d.lockForConfiguration()
                        if d.isFocusModeSupported(.continuousAutoFocus) {
                            d.focusMode = .continuousAutoFocus
                        }
                        d.unlockForConfiguration()
                    } catch {}
                }
                focusRestoreWork?.cancel()
                focusRestoreWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            } else {
                // 开关关闭：临时对焦一次，autoFocus 完成后自动锁定；扫码成功/点击画面都走这里
                do {
                    try device.lockForConfiguration()
                    if device.isFocusPointOfInterestSupported {
                        device.focusPointOfInterest = center
                    }
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                    device.unlockForConfiguration()
                } catch {}
            }
        }

        // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

        func captureOutput(_ output: AVCaptureOutput,
                           didOutput sampleBuffer: CMSampleBuffer,
                           from connection: AVCaptureConnection) {
            guard shouldAnalyzeNow() else { return }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

            analyzer.fullFallbackEnabled = settings.highSensitivity
            if let text = analyzer.analyze(pixelBuffer: pixelBuffer), !text.isEmpty {
                handleDetected(text)
                return
            }

            // 本帧失败：连续失败满「对焦间隔」后触发中心自动对焦（对应 Android 对焦 watchdog）
            let now = CACurrentMediaTime()
            if failSince == 0 {
                failSince = now
            }
            guard settings.autoFocusEnabled else { return }
            let interval = Double(max(100, min(settings.autoFocusIntervalMs, 5000))) / 1000.0
            if failSince > 0,
               now - failSince >= interval,
               now - lastAutoFocusTrigger >= interval {
                lastAutoFocusTrigger = now
                failSince = now
                DispatchQueue.main.async { [weak self] in
                    self?.triggerCenterAutoFocus(onPoint: nil)
                }
            }
        }

        private func handleDetected(_ text: String) {
            stateLock.lock()
            awaitingResume = true
            stateLock.unlock()
            failSince = 0
            analyzer.reset()

            // 对应 Android onScanResultCallback：对焦开关关闭时，每次扫码成功后自动对画面中心对焦一次
            if !settings.autoFocusEnabled {
                DispatchQueue.main.async { [weak self] in
                    self?.triggerCenterAutoFocus(onPoint: nil)
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.parent.onResult(text)
            }
        }
    }
}


#Preview {
    ScanWeighView(withoutScale: false)
}
