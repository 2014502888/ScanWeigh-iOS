# 扫码称重 (ScanWeigh) — iOS 版

由 Android 原生版移植的 iOS 版，使用 **Swift + SwiftUI + AVFoundation + CoreBluetooth + SQLite**，相机扫码使用 **zxing-cpp 3.2.3**。

---

## 功能对照（与 Android 版一致，已去除账号登录）

| 功能 | 说明 |
|---|---|
| 连接电子秤 | 蓝牙 BLE 扫描 FAYA / JNT 电子秤，自动发现服务并订阅数据 |
| 实时称重 | 解析电子秤 ASCII 帧（Co1 通讯格式：`54.3200=` / `54.320-=`）及 `ST/US/OL xx.xxkg` 格式 |
| 扫码称重 | AVFoundation 相机 + zxing-cpp Code128 扫码，13 位数字条码（1/8/9 开头），自动保存记录 |
| 重量锁定 | 手动输入 / 左右两个固定重量三种互斥锁定，扫码按锁定重量记录 |
| 声音 + 震动 | 扫码成功/重复分别播放 success.wav / repeat.wav 并震动，可开关 |
| 临时列表 | 固定 5 条高度可滚动查看全部，显示当前已扫件数，可删除 |
| 历史记录 | 按日期查询定位、删除单条 / 折叠内单条 / 清空当日、导出折叠与二次导出、内嵌 XLSX 查看 |
| 导出 Excel | 生成 .xlsx（单号固定，重量/时间可设置），默认文件名「月.日+客户名+件数」可手动修改 |
| 相机设置 | 高灵敏度全屏、小码/远景 2 倍变焦、强光/反光、自动对焦与间隔、扫码间隔 |

> 注：原 Android 版的账号登录（40 账号白名单 + 固定密码）已按要求移除，应用启动直接进入主页。

## 工程结构

```
ScanWeigh-iOS/
├── ScanWeigh.xcodeproj/          # Xcode 工程（含共享 Scheme）
├── ScanWeigh/
│   ├── App/
│   │   ├── ScanWeighApp.swift    # 应用入口（直接进入主页）
│   │   └── ToastCenter.swift     # 全局 Toast 提示
│   ├── Models/
│   │   └── HistoricalData.swift  # 历史记录模型
│   ├── Services/
│   │   ├── DatabaseService.swift     # SQLite（对应 Room/DAO）
│   │   ├── BluetoothScaleManager.swift # 蓝牙 BLE（对应 DeviceCommunicateHelper）
│   │   ├── WeightParser.swift        # 重量解析（对应 parse()）
│   │   ├── ExcelExporter.swift       # xlsx 导出（对应 POI）
│   │   ├── XlsxParser.swift          # 内嵌 xlsx 解析
│   │   ├── AppSettings.swift         # 设置持久化
│   │   └── AppExpiry.swift           # 过期检查（2099-12-1）
│   ├── Views/
│   │   ├── MainView.swift        # 主页（连接秤/扫码/历史/设置）
│   │   ├── ScanWeighView.swift   # 扫码称重页（相机+重量+列表+快捷开关）
│   │   ├── HistoryView.swift     # 历史记录页（查询/删除/折叠导出/内嵌查看）
│   │   ├── XlsxViewerScreen.swift # 内嵌 XLSX 查看器
│   │   ├── SettingsView.swift    # 设置页
│   │   └── Code128Analyzer.swift # Code128 图像分析与兜底策略
│   ├── Assets.xcassets
│   ├── Info.plist
│   └── ScanWeigh.entitlements
├── .github/workflows/ios-build.yml  # GitHub Actions 云编译
├── ExportOptions.plist              # IPA 导出配置
└── README.md
```

---

## 一、最重要的事：确认你的电子秤支持 BLE

> Android 版通过**经典蓝牙 SPP 串口**连接电子秤；**iPhone 只支持 BLE 低功耗蓝牙**，这是 iOS 系统限制，无法绕过。

**如何判断秤是否支持 BLE：**
1. 查看秤的说明书 / 包装盒参数：标注"蓝牙 4.0 / BLE / 低功耗蓝牙"即支持；
2. 用 iPhone 的"设置 → 蓝牙"搜索：能搜到秤且点击可连接（无需 PIN）即为 BLE；
3. 秤上的蓝牙图标是否标注"BLE"字样。

**如果秤只支持经典蓝牙（不支持 BLE）：**
- 无法与 iPhone 直接连接；
- 需要外接 **BLE 透传适配器**（如 JDY-08 / HM-10 模块改装，或成品"蓝牙转 BLE 秤适配器"），让秤数据经适配器以 BLE 广播给 iPhone；
- 或更换支持 BLE 的电子秤。

**BLE 适配（如你的秤需要指定 Service / Characteristic）：**
`Services/BluetoothScaleManager.swift` 顶部有两个可配置项：

```swift
var preferredServiceUUID: String? = nil   // 如 "FFE0"
var preferredNotifyUUID: String? = nil    // 如 "FFE1"
```

默认留空 = 连接后自动发现所有服务、自动订阅第一个"可通知"特征，大多数秤开箱即用。

---

## 二、云编译（GitHub Actions）— 无需 Mac

### 第 1 步：上传工程到 GitHub

```bash
git init
git add .
git commit -m "iOS ScanWeigh"
git branch -M main
git remote add origin https://github.com/<你的用户名>/ScanWeigh-iOS.git
git push -u origin main
```

推送后 Actions 会自动运行，先执行**模拟器编译检查**（无需证书即可验证代码可编译）。

### 第 2 步：配置 Apple 证书（生成可安装的 IPA）

需要：Apple Developer 账号（个人 $99/年，或 Apple Developer Program）。

在 Mac（或任何电脑）上：
1. 打开 [developer.apple.com](https://developer.apple.com) → Certificates 创建 **iOS Distribution / Apple Development 证书**（或 Xcode → Settings → Accounts 里用自动管理导出）；
2. 导出证书为 `.p12`（含私钥，设置密码）；
3. 在 [developer.apple.com](https://developer.apple.com) → Identifiers 注册 Bundle ID：**`com.tanchjim.scanweigh`**（或改成你自己的）；
4. 创建 Development Provisioning Profile，绑定 App ID + 你的测试设备 UDID；
5. 导出 profile 的 **UUID**：`security cms -D -i profile.mobileprovision | grep UUID -A1`（或直接看文件名）。

然后在 GitHub 仓库 **Settings → Secrets and variables → Actions** 添加：

| Secret 名称 | 值 |
|---|---|
| `IOS_CERTIFICATE` | 证书 .p12 文件内容 base64（`base64 -i cert.p12` 输出） |
| `IOS_CERTIFICATE_PASSWORD` | .p12 的密码 |
| `IOS_PROVISIONING_PROFILE` | profile 文件内容 base64 |
| `IOS_PROFILE_UUID` | profile 的 UUID |

### 第 3 步：获取 IPA

### 第 3 步：获取 IPA

推送 / 手动运行 workflow 后，Actions 会直接编译真机 Release 未签名包并打包成 TrollStore IPA，在 Actions 运行页的 Artifacts 下载 **ScanWeigh-trollstore-ipa**。

### 第 4 步：安装到 iPhone

- 用 macOS 的 **Apple Configurator** 或 **Finder** 安装 ipa；
- 或先上传 App Store Connect 用 **TestFlight** 分发（需要先在 App Store Connect 创建 App、填好隐私信息）。

> 免费 Apple ID 无法在 CI 上签名；免费账号只能在本地 Mac + Xcode 里对自己手机签名运行。

---

## 三、本地编译（有 Mac）

1. 安装 Xcode（App Store，15+ 即可）；
2. 打开 `ScanWeigh.xcodeproj`；
3. 在 Signing & Capabilities 里选择你的 Team，把 Bundle ID 改为你自己的；
4. 连接 iPhone，选择设备直接 Run。

---

## 四、常见问题

**Q: iPhone 搜不到电子秤？**
A: 确认秤支持 BLE（见上文）；确认手机蓝牙已开；在"连接电子秤"弹窗里点右上角刷新。

**Q: 连接上了但重量一直显示 0？**
A: 打开 Xcode 控制台看蓝牙日志；若秤的 Service/Characteristic UUID 特殊，按上文配置 `preferredServiceUUID` / `preferredNotifyUUID`。

**Q: 重量显示格式？**
A: 解析逻辑与 Android 一致：hex → ASCII → 提取数字；支持 `54.3200=`（Co1 帧）、`ST 12.34kg` 等格式；负数 `54.320-=` 也能正确识别。

**Q: 数据库在哪？**
A: SQLite 文件 `scanweigh.db` 存于 App 沙盒 Documents 目录，结构与 Android Room 一致（historicalData 表，code 唯一索引）。

---

## 技术说明

- 部署目标：iOS 15.0+（iPhone / iPad）
- 第三方依赖：zxing-cpp 3.2.3（Swift Package Manager）
- 系统能力：SQLite3、Compression/zlib、AVFoundation、CoreBluetooth、AVSpeechSynthesizer
- 数据协议、过期日期等与 Android 版保持一致（账号登录已移除）
