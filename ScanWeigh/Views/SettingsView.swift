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
                    Toggle("高灵敏度识别", isOn: $settings.highSensitivity)
                        .font(.system(size: 15))
                        .tint(.blue)
                    Toggle("小码/远景模式", isOn: $settings.smallCodeZoom)
                        .font(.system(size: 15))
                        .tint(.blue)
                    Toggle("强光/反光模式", isOn: $settings.hardLightMode)
                        .font(.system(size: 15))
                        .tint(.blue)
                    Toggle("自动对焦", isOn: $settings.autoFocusEnabled)
                        .font(.system(size: 15))
                        .tint(.blue)

                    HStack {
                        Text("自动对焦间隔")
                            .font(.system(size: 15))
                            .fixedSize()
                        Spacer(minLength: 6)
                        Text("毫秒")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        TextField("100~5000", text: $afIntervalText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 90)
                            .font(.system(size: 15))
                            .focused($afFocused)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { afFocused = true }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("扫码间隔")
                            .font(.system(size: 15))
                        Picker("扫码间隔", selection: Binding(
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
                    Text("摄像头设置")
                } footer: {
                    Text("高灵敏度识别：连续失败后补扫全屏上下区域并轮换增强策略。\n小码/远景模式：开启 2 倍变焦。\n强光/反光模式：压暗曝光，减少反光白斑。\n自动对焦：开启时连续自动对焦，识别失败按间隔自动中心对焦；关闭时锁定焦距，扫码成功或点击画面时临时对焦一次后重新锁定。\n自动对焦间隔范围 100~5000 毫秒，默认 500。\n扫码间隔：扫码成功后暂停识别的时间，可选 0.5 / 1 / 2 秒。")
                        .font(.system(size: 12))
                }

                Section {
                    Toggle("单号（固定导出）", isOn: .constant(true))
                        .font(.system(size: 15))
                        .tint(.blue)
                        .disabled(true)
                    Toggle("重量", isOn: $settings.exportIncludeWeight)
                        .font(.system(size: 15))
                        .tint(.blue)
                    Toggle("时间", isOn: $settings.exportIncludeTime)
                        .font(.system(size: 15))
                        .tint(.blue)
                } header: {
                    Text("导出设置")
                } footer: {
                    Text("导出 xlsx 时单号固定导出，重量、时间按需勾选。")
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
