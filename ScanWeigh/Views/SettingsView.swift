import SwiftUI

/// 设置页，对应 Android 端设置界面
/// 配置：固定重量1 / 固定重量2 / 提示音 / 震动 / 摄像头扫码设置 / 导出设置
struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var toast = ToastCenter.shared
    @Environment(\.dismiss) private var dismiss

    @State private var leftText = ""
    @State private var rightText = ""
    @State private var afIntervalText = ""
    // 整行点击时聚焦对应输入框
    @FocusState private var leftFocused: Bool
    @FocusState private var rightFocused: Bool
    @FocusState private var afFocused: Bool

    var body: some View {
        NavigationView {
            Form {
                Section {
                    // 浅色注释与"固定重量"并列在同一行（中间位置），不占用第二行
                    HStack {
                        Text("固定重量")
                            .font(.system(size: 15))
                            .fixedSize()
                        Spacer(minLength: 6)
                        Text("扫码页第一个固定重量")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        TextField("请输入克数", text: $leftText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 105)
                            .font(.system(size: 15))
                            .focused($leftFocused)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { leftFocused = true }

                    HStack {
                        Text("固定重量")
                            .font(.system(size: 15))
                            .fixedSize()
                        Spacer(minLength: 6)
                        Text("扫码页第二个固定重量")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        TextField("请输入克数", text: $rightText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 105)
                            .font(.system(size: 15))
                            .focused($rightFocused)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { rightFocused = true }
                } header: {
                    Text("固定重量（克）")
                }

                Section(header: Text("提示")) {
                    Toggle("声音提示", isOn: $settings.soundEnabled)
                        .font(.system(size: 15))
                        .tint(.blue)
                    Toggle("震动提示", isOn: $settings.vibrationEnabled)
                        .font(.system(size: 15))
                        .tint(.blue)
                }

                Section {
                    toggleRow("高灵敏度识别（全屏）",
                              subtitle: "优先扫中心区域；连续失败后自动补扫上/下区域覆盖全屏，条码偏框也能扫",
                              isOn: $settings.highSensitivity)
                    toggleRow("小码/远景模式（2倍变焦）",
                              subtitle: "条码较远或较小扫不到时开启，画面放大2倍；近距正常扫码保持关闭",
                              isOn: $settings.smallCodeZoom)
                    toggleRow("强光/反光模式（反光）",
                              subtitle: "头顶灯反光导致扫不到时开启，画面会自动压暗",
                              isOn: $settings.hardLightMode)
                    toggleRow("自动对焦（对焦）",
                              subtitle: "开启：连续自动对焦，识别失败自动中心对焦；关闭：锁定当前焦距，扫码成功或点击画面时临时对焦一次后重新锁定",
                              isOn: $settings.autoFocusEnabled)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("自动对焦间隔（毫秒）")
                                .font(.system(size: 15))
                                .fixedSize()
                            Spacer(minLength: 6)
                            TextField("100~5000", text: $afIntervalText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: 90)
                                .font(.system(size: 15))
                                .focused($afFocused)
                            Text("ms")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { afFocused = true }
                        Text("开启自动对焦时生效：连续失败满该时间触发中心对焦，之后同间隔重试；默认500ms，最小100ms")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("扫码间隔时间")
                            .font(.system(size: 15))
                        Text("扫到一个码后暂停多久再扫下一个，太快会重复录入")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Picker("扫码间隔时间", selection: Binding(
                            get: { settings.scanCooldownMs },
                            set: { settings.scanCooldownMs = $0 }
                        )) {
                            Text("0.5秒").tag(500)
                            Text("1秒").tag(1000)
                            Text("2秒").tag(2000)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                } header: {
                    Text("摄像头（仅相机模式生效，即时保存）")
                }

                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("客户名称")
                                .font(.system(size: 15))
                                .fixedSize()
                            Spacer(minLength: 6)
                            TextField("如 张子忠", text: $settings.exportCustomerName)
                                .multilineTextAlignment(.trailing)
                                .font(.system(size: 15))
                                .disableAutocorrection(true)
                                .autocapitalization(.none)
                        }
                        Text("用于生成导出默认文件名：月.日 + 客户名称 + 导出件数，例如 1.1张子忠888；导出时可手动修改")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    toggleRow("单号",
                              subtitle: "固定导出，不可关闭",
                              isOn: .constant(true),
                              disabled: true)
                    toggleRow("重量",
                              subtitle: "导出时包含重量列",
                              isOn: $settings.exportIncludeWeight)
                    toggleRow("时间",
                              subtitle: "导出时包含时间列",
                              isOn: $settings.exportIncludeTime)
                } header: {
                    Text("导出内容（即时保存，仅影响之后导出的表格）")
                } footer: {
                    Text("单号固定导出；重量、时间可分别开关。设置仅影响导出的表格列与默认文件名，不影响扫码与历史记录显示。")
                        .font(.system(size: 12))
                }

                Section {
                    Button {
                        save()
                    } label: {
                        Text("保存设置")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 20)
                    }
                    .listRowBackground(Color.blue)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                leftText = "\(settings.leftLockGrams)"
                rightText = "\(settings.rightLockGrams)"
                afIntervalText = "\(settings.autoFocusIntervalMs)"
            }
            // sheet 模态内挂自己的 toast 层
            .toast()
        }
    }

    // MARK: - 设置行（标题 + 安卓同款括号/说明文案）

    private func toggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>, disabled: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: isOn)
                .font(.system(size: 15))
                .tint(.blue)
                .disabled(disabled)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 保存

    private func save() {
        let left = Int(leftText.trimmingCharacters(in: .whitespacesAndNewlines))
        let right = Int(rightText.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let left = left, left > 0, let right = right, right > 0 else {
            toast.show("请输入有效的克数")
            return
        }
        let af = Int(afIntervalText.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let af = af, af >= 100, af <= 5000 else {
            toast.show("自动对焦间隔需为 100~5000 的整数")
            return
        }
        settings.leftLockGrams = left
        settings.rightLockGrams = right
        settings.autoFocusIntervalMs = af
        dismiss()
    }
}

#Preview {
    SettingsView()
}
