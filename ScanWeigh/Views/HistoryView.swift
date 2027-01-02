import SwiftUI
import UIKit

/// 历史记录页，对应 Android 端 HistoricalDataActivity
/// 功能：按日期查询、未导出列表 + 导出折叠区、查询定位（未导出/折叠均可命中红框高亮）、
/// 单条/折叠删除、清空当日、导出 xlsx（按设置列）、折叠二次导出、内嵌 XLSX 查看器
struct HistoryView: View {
    @ObservedObject private var toast = ToastCenter.shared

    @State private var currentDate = Date()
    @State private var allItems: [HistoricalData] = []
    @State private var items: [HistoricalData] = []
    @State private var foldedRecords: [ExportRecord] = []
    @State private var expandedIds: Set<Int64> = []
    @State private var listHitCode: String?
    @State private var foldedHitCode: String?
    @State private var scrollTarget: String?

    @State private var showExportInput = false
    @State private var exportFileName = ""
    @State private var exportURL: URL?
    @State private var showShareSheet = false
    @State private var showDatePicker = false
    @State private var exportTargetRecord: ExportRecord?

    @State private var viewingXlsx: XlsxFileItem?

    // 查询
    @State private var showQuery = false
    @State private var queryText = ""
    @FocusState private var queryFocused: Bool
    @FocusState private var exportNameFocused: Bool

    // 统一确认弹窗
    @State private var confirmDialog: ConfirmDialogModel?

    private var dateText: String {
        Self.dateFormatter.string(from: currentDate)
    }

    private var allMap: [String: HistoricalData] {
        var map: [String: HistoricalData] = [:]
        for item in allItems {
            map[item.code] = item
        }
        return map
    }

    private var visibleFolded: [ExportRecord] {
        return foldedRecords
    }

    var body: some View {
        VStack(spacing: 0) {
            dateBar

            Divider()

            if showQuery {
                queryBar
                Divider()
            }

            // 当日统计（对应 Android tvEntered：未导出数量）
            HStack {
                Text("当日已录入: \(items.count)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if items.isEmpty && foldedRecords.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 42))
                        .foregroundColor(.secondary)
                    Text("暂无数据")
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                dataList
            }
        }
        .navigationTitle("历史记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if !showQuery {
                    Button {
                        openQuery()
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("查询记录")

                    Button {
                        exportAction()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出Excel")

                    Button(role: .destructive) {
                        clearTodayAction()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("清空当日数据")
                }
            }
        }
        .sheet(isPresented: $showDatePicker) {
            DatePickerSheet(selected: $currentDate) {
                resetQueryState()
                reload()
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = exportURL {
                ShareSheet(items: [url])
            }
        }
        .fullScreenCover(item: $viewingXlsx) { item in
            XlsxViewerScreen(item: item)
        }
        .overlay {
            if showExportInput {
                exportInputOverlay
            }
            if let dialog = confirmDialog {
                confirmOverlay(dialog)
            }
        }
        .onAppear(perform: reload)
        // 挂自己的 toast 层（模态/多级页面下根视图 toast 可能被遮挡）
        .toast()
    }

    // MARK: - 日期栏

    private var dateBar: some View {
        HStack(spacing: 12) {
            Button {
                changeDate(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(Circle())
            }

            Button {
                showDatePicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                    Text(dateText)
                        .font(.system(size: 16, weight: .medium))
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(8)
            }

            Button {
                changeDate(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(Circle())
            }

            Spacer()

            Button("今天") {
                currentDate = Date()
                resetQueryState()
                reload()
            }
            .font(.system(size: 14))
            .foregroundColor(Color.blue)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 查询输入栏

    private var queryBar: some View {
        HStack(spacing: 8) {
            TextField("扫码或输入单号，回车定位当日记录", text: $queryText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 15))
                .submitLabel(.search)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .focused($queryFocused)
                .onSubmit { doQuery() }

            Button("查询") { doQuery() }
                .font(.system(size: 14, weight: .medium))

            Button("收起") { closeQuery() }
                .font(.system(size: 14))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - 数据列表（折叠区 + 未导出列表）

    private var dataList: some View {
        ScrollViewReader { proxy in
            List {
                if !foldedRecords.isEmpty {
                    Section {
                        ForEach(visibleFolded) { record in
                            FoldedCardView(
                                record: record,
                                detailRecords: detailRecords(for: record),
                                isExpanded: expandedIds.contains(record.id),
                                hitCode: foldedHitCode,
                                onToggle: { toggleFold(record) },
                                onOpen: { openFolded(record) },
                                onReExport: { beginReExport(record) },
                                onDelete: { confirmDeleteFoldedRecord(record) },
                                onDeleteDetail: { code in confirmDeleteFoldedItem(record: record, code: code) }
                            )
                            .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .id("folded-card-\(record.id)")
                        }
                    } header: {
                        Text("以上是导出的数据（点击展开查看明细）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .textCase(nil)
                            .background(ScrollBounceLock())
                    }
                }

                if !items.isEmpty {
                    Section {
                        ForEach(items) { item in
                            historyRow(item)
                                .id("history-\(item.code)")
                                .swipeActions(edge: .trailing) {
                                    // 不用 destructive role：role 会先播放系统行删除动画（下方行上弹），
                                    // 但实际删除要等确认弹窗，导致弹窗出现时行又弹回、产生闪动。
                                    // 改为普通按钮 + 红色 tint，滑动操作仍为红底，确认后才真正删除。
                                    Button {
                                        confirmDeleteMainItem(item)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    .tint(.red)
                                }
                        }
                    } header: {
                        Text(foldedRecords.isEmpty ? "未导出的数据" : "以下是未导出的数据（可继续导出）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .textCase(nil)
                            .background(ScrollBounceLock())
                    }
                }
            }
            .listStyle(.insetGrouped)
            .onChange(of: scrollTarget) { target in
                guard let target = target else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
    }

    private func historyRow(_ item: HistoricalData) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.code)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                Text("\(item.weight) g")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Text(item.time)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
        .overlay {
            if listHitCode == item.code {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.red, lineWidth: 2)
                    .padding(.horizontal, -6)
                    .padding(.vertical, -4)
            }
        }
    }

    private func detailRecords(for record: ExportRecord) -> [HistoricalData] {
        let map = allMap
        return record.codeList.compactMap { map[$0] }
    }

    // MARK: - 确认弹窗

    private func presentConfirm(title: String,
                                message: String,
                                note: String? = nil,
                                confirmText: String = "确定",
                                cancelText: String = "取消",
                                destructive: Bool = false,
                                action: @escaping () -> Void) {
        confirmDialog = ConfirmDialogModel(title: title,
                                           message: message,
                                           note: note,
                                           confirmText: confirmText,
                                           cancelText: cancelText,
                                           destructive: destructive,
                                           onConfirm: action)
    }

    private func confirmOverlay(_ dialog: ConfirmDialogModel) -> some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                if !dialog.title.isEmpty {
                    Text(dialog.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color.appForeground)
                        .multilineTextAlignment(.center)
                }
                Text(dialog.message)
                    .font(.system(size: 15))
                    .foregroundColor(Color.appForeground)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = dialog.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    Button(dialog.cancelText) {
                        confirmDialog = nil
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.gray)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.gray.opacity(0.15)))

                    Button(dialog.confirmText) {
                        let action = dialog.onConfirm
                        confirmDialog = nil
                        action()
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(dialog.destructive ? Color.red : Color.blue))
                }
                .padding(.top, 4)
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            // 不透明弹窗底色，避免后面的列表内容透出来
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .secondarySystemBackground)))
            .padding(.horizontal, 36)
        }
    }

    // MARK: - 逻辑

    private func reload() {
        let date = dateText
        let all = DatabaseService.shared.queryByDate(date)
        let exports = DatabaseService.shared.queryExportByDate(date)
        let exportedCodes = Set(exports.flatMap { $0.codeList })

        allItems = all
        foldedRecords = exports
        items = all.filter { !exportedCodes.contains($0.code) }
        expandedIds = expandedIds.intersection(Set(exports.map { $0.id }))

        if let hit = listHitCode, !items.contains(where: { $0.code == hit }) {
            listHitCode = nil
        }
        if let hit = foldedHitCode, !exports.contains(where: { $0.codeList.contains(hit) }) {
            foldedHitCode = nil
        }
    }

    private func changeDate(by days: Int) {
        // 不允许翻到未来日期（与日期选择器上限 Date() 保持一致）
        guard let newDate = Calendar.current.date(byAdding: .day, value: days, to: currentDate),
              newDate <= Date() else { return }
        currentDate = newDate
        resetQueryState()
        reload()
    }

    private func resetQueryState() {
        listHitCode = nil
        foldedHitCode = nil
        expandedIds.removeAll()
        scrollTarget = nil
        queryText = ""
        showQuery = false
        queryFocused = false
    }

    // MARK: - 查询定位

    private func openQuery() {
        showQuery = true
        queryText = ""
        DispatchQueue.main.async { queryFocused = true }
    }

    private func closeQuery() {
        queryFocused = false
        listHitCode = nil
        foldedHitCode = nil
        expandedIds.removeAll()
        scrollTarget = nil
        queryText = ""
        showQuery = false
        reload()
    }

    private func doQuery() {
        let keyword = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            toast.show("请输入单号")
            return
        }

        // 1) 未导出列表
        if items.contains(where: { $0.code == keyword }) {
            listHitCode = keyword
            foldedHitCode = nil
            expandedIds.removeAll()
            reload()
            queryText = ""
            scrollTarget = nil
            DispatchQueue.main.async {
                scrollTarget = "history-\(keyword)"
            }
            return
        }

        // 2) 折叠内容（已导出也能查到：自动展开对应折叠项并红框高亮）
        if let foldedHit = foldedRecords.first(where: { $0.codeList.contains(keyword) }) {
            listHitCode = nil
            foldedHitCode = keyword
            expandedIds = [foldedHit.id]
            reload()
            queryText = ""
            scrollTarget = nil
            DispatchQueue.main.async {
                scrollTarget = "folded-card-\(foldedHit.id)"
            }
            toast.show("已定位到折叠内容「\(foldedHit.exportName)」")
            return
        }

        // 3) 未找到：清空所有定位状态与高亮
        toast.show("未找到该单号")
        listHitCode = nil
        foldedHitCode = nil
        expandedIds.removeAll()
        queryText = ""
        reload()
    }

    // MARK: - 折叠区操作

    private func toggleFold(_ record: ExportRecord) {
        if expandedIds.contains(record.id) {
            expandedIds.remove(record.id)
        } else {
            // 展开独占：同时只允许一项展开
            expandedIds = [record.id]
        }
    }

    private func openFolded(_ record: ExportRecord) {
        let all = DatabaseService.shared.queryByDate(dateText)
        var map: [String: HistoricalData] = [:]
        for item in all { map[item.code] = item }
        let records = record.codeList.compactMap { map[$0] }
        guard !records.isEmpty else {
            toast.show("折叠内容为空或记录已删除")
            return
        }
        guard let url = ExcelExporter.export(excelName: record.exportName, dataList: records) else {
            toast.show("打开失败，无法重新生成文件")
            return
        }
        viewingXlsx = XlsxFileItem(url: url, name: record.exportName)
    }

    private func beginReExport(_ record: ExportRecord) {
        exportTargetRecord = record
        // 二次导出保持原逻辑：默认沿用原折叠名称，仍可手动修改
        exportFileName = record.exportName
        showExportInput = true
        DispatchQueue.main.async { exportNameFocused = true }
    }

    private func confirmDeleteFoldedRecord(_ record: ExportRecord) {
        presentConfirm(title: "",
                       message: "是否删除折叠内容「\(record.exportName)」？",
                       note: "（删除后其中的单号将恢复为未导出状态）",
                       confirmText: "确定",
                       cancelText: "取消",
                       destructive: true) {
            DatabaseService.shared.deleteExportRecord(id: record.id)
            expandedIds.remove(record.id)
            reload()
            toast.show("已删除折叠内容")
        }
    }

    private func confirmDeleteFoldedItem(record: ExportRecord, code: String) {
        presentConfirm(title: "",
                       message: "是否删除单号 \(code)？（将从历史记录与折叠内容中删除）",
                       confirmText: "确定",
                       cancelText: "取消",
                       destructive: true) {
            DatabaseService.shared.deleteCodeEverywhere(code)
            if let latest = DatabaseService.shared.queryExportByDate(dateText).first(where: { $0.id == record.id }),
               latest.codeList.isEmpty {
                expandedIds.remove(latest.id)
            }
            reload()
            toast.show("删除成功")
        }
    }

    // MARK: - 未导出列表操作

    private func confirmDeleteMainItem(_ item: HistoricalData) {
        presentConfirm(title: "",
                       message: "是否删除 \(item.code) 记录",
                       confirmText: "确定",
                       cancelText: "取消",
                       destructive: true) {
            DatabaseService.shared.deleteCodeEverywhere(item.code)
            if listHitCode == item.code { listHitCode = nil }
            reload()
            toast.show("删除成功")
        }
    }

    // MARK: - 清空当日

    private func clearTodayAction() {
        if items.isEmpty && foldedRecords.isEmpty {
            toast.show("当日暂无数据，无法清空")
            return
        }
        presentConfirm(title: "",
                       message: "是否清空 \(dateText) 下的所有数据？",
                       note: "（包含所有已导出的折叠内容）",
                       confirmText: "确定",
                       cancelText: "取消",
                       destructive: true) {
            DatabaseService.shared.deleteDateEverywhere(dateText)
            expandedIds.removeAll()
            listHitCode = nil
            foldedHitCode = nil
            reload()
            toast.show("数据删除成功")
        }
    }

    // MARK: - 导出

    private func exportAction() {
        // 对应 Android exportXSL：无数据提示，有数据输入文件名
        if items.isEmpty {
            toast.show("今日暂无数据 无法导出")
        } else {
            exportTargetRecord = nil
            exportFileName = defaultExportName(count: items.count)
            showExportInput = true
            DispatchQueue.main.async { exportNameFocused = true }
        }
    }

    /// 首次导出默认名：开关关闭返回空（自定义输入）；开启时为 月.日 + 客户名(可空) + 实际导出件数
    private func defaultExportName(count: Int) -> String {
        guard AppSettings.shared.exportDefaultNameEnabled else { return "" }
        let datePart = Self.exportNameDateFormatter.string(from: currentDate)
        let customer = AppSettings.shared.exportCustomerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(datePart)\(customer)\(count)"
    }

    private func closeExportInput() {
        showExportInput = false
        exportTargetRecord = nil
        exportNameFocused = false
    }

    /// 导出文件名输入弹窗（自定义 overlay，确保键盘可输入）
    private var exportInputOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { closeExportInput() }

            VStack(spacing: 16) {
                Text("导出xlsx")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color.appForeground)

                TextField("请输入导出的文件名", text: $exportFileName)
                    .font(.system(size: 16))
                    .foregroundColor(Color.appForeground)
                    .focused($exportNameFocused)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.gray.opacity(0.5), lineWidth: 1))

                HStack(spacing: 12) {
                    Button("取消") { closeExportInput() }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.gray)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.gray.opacity(0.15)))

                    Button("确定") { doExport() }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.blue))
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            // 不透明弹窗底色，避免后面的列表内容透出来
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .secondarySystemBackground)))
            .padding(.horizontal, 36)
        }
    }

    private func doExport() {
        let name = ExcelExporter.exportBaseName(exportFileName)
        guard !name.isEmpty else {
            toast.show("导出失败，请输入文件名")
            return
        }

        // 折叠二次导出
        if let record = exportTargetRecord {
            if foldedRecords.contains(where: { $0.id != record.id && $0.exportName == name }) {
                toast.show("已有该文件名的折叠项，请换个文件名导出")
                return
            }
            let all = DatabaseService.shared.queryByDate(dateText)
            var map: [String: HistoricalData] = [:]
            for item in all { map[item.code] = item }
            let records = record.codeList.compactMap { map[$0] }
            guard !records.isEmpty else {
                toast.show("折叠内容为空或记录已删除")
                return
            }
            guard let url = ExcelExporter.export(excelName: name, dataList: records) else {
                toast.show("导出失败")
                return
            }
            let updated = DatabaseService.shared.insertExportRecord(id: record.id,
                                                                     exportName: name,
                                                                     date: record.date,
                                                                     time: Self.minuteFormatter.string(from: Date()),
                                                                     codes: records.map { $0.code }.joined(separator: ","))
            guard updated > 0 else {
                toast.show("导出失败")
                return
            }
            closeExportInput()
            reload()
            exportURL = url
            showShareSheet = true
            toast.show("导出成功")
            return
        }

        // 未导出数据导出
        if foldedRecords.contains(where: { $0.exportName == name }) {
            toast.show("已有该文件名的折叠项，请换个文件名导出")
            return
        }
        guard !items.isEmpty else {
            toast.show("暂无未导出的数据")
            return
        }
        let exportItems = items
        guard let url = ExcelExporter.export(excelName: name, dataList: exportItems) else {
            toast.show("导出失败")
            return
        }
        guard DatabaseService.shared.saveExportRecord(exportName: name,
                                                      date: dateText,
                                                      time: Self.minuteFormatter.string(from: Date()),
                                                      codes: exportItems.map { $0.code }) else {
            toast.show("导出失败，记录保存失败")
            return
        }
        closeExportInput()
        reload()
        exportURL = url
        showShareSheet = true
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-M-d"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let minuteFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let exportNameDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M.d"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}

// MARK: - 确认弹窗数据

private struct ConfirmDialogModel: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let note: String?
    let confirmText: String
    let cancelText: String
    let destructive: Bool
    let onConfirm: () -> Void
}

// MARK: - 折叠项卡片

private struct FoldedCardView: View {
    let record: ExportRecord
    let detailRecords: [HistoricalData]
    let isExpanded: Bool
    let hitCode: String?
    let onToggle: () -> Void
    let onOpen: () -> Void
    let onReExport: () -> Void
    let onDelete: () -> Void
    let onDeleteDetail: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Button(action: onToggle) {
                    HStack(spacing: 4) {
                        Text(isExpanded ? "▾" : "▸")
                            .font(.system(size: 12))
                            .foregroundColor(.primary)
                        Text(record.exportName)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                pillButton("打开", color: Color.blue, action: onOpen)
                pillButton(isExpanded ? "折叠" : "展开", color: Color.blue, action: onToggle)
                pillButton("导出", color: Color.blue, action: onReExport)
                pillButton("删除", color: Color.red, action: onDelete)
            }

            Text("\(record.time) 导出的（\(record.codeList.count)条）")
                .font(.system(size: 10))
                .foregroundColor(.primary)
                .lineLimit(1)

            if isExpanded {
                if detailRecords.isEmpty {
                    Text("折叠内容为空或记录已删除")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(detailRecords) { item in
                                    detailRow(item)
                                        .id("folded-\(item.code)")
                                }
                            }
                            .padding(.top, 6)
                            // 明细未超出 280pt 时禁用内层滚动，避免和/或带动外层列表；超出时仅纵向无回弹滚动
                            .background(ScrollBounceLock(disableWhenFits: true))
                        }
                        .frame(maxHeight: 280)
                        .onAppear { scrollToHit(proxy) }
                        .onChange(of: hitCode) { _ in scrollToHit(proxy) }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .secondarySystemBackground)))
    }

    private func pillButton(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(color))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func detailRow(_ item: HistoricalData) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.code)
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                Text("\(item.weight) g")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Text(item.time)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Button {
                onDeleteDetail(item.code)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundColor(.red)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .tertiarySystemBackground)))
        .overlay {
            if hitCode == item.code {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.red, lineWidth: 2)
            }
        }
    }

    private func scrollToHit(_ proxy: ScrollViewProxy) {
        guard let code = hitCode, detailRecords.contains(where: { $0.code == code }) else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo("folded-\(code)", anchor: .center)
            }
        }
    }
}

/// 日期选择弹窗（对应 Android MaterialDatePicker）
private struct DatePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selected: Date
    let onConfirm: () -> Void
    @State private var draftDate: Date

    init(selected: Binding<Date>, onConfirm: @escaping () -> Void) {
        self._selected = selected
        self.onConfirm = onConfirm
        self._draftDate = State(initialValue: selected.wrappedValue)
    }

    var body: some View {
        NavigationView {
            DatePicker("选择日期",
                       selection: $draftDate,
                       in: Date.distantPast...Date(),
                       displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle("选择日期")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("确定") {
                            selected = draftDate
                            onConfirm()
                            dismiss()
                        }
                    }
                }
        }
    }
}

/// 系统分享面板（导出 Excel 后分享）
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

#Preview {
    NavigationView {
        HistoryView()
    }
}
