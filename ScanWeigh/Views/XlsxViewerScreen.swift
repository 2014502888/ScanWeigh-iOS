import SwiftUI
import UIKit

/// 内嵌 XLSX 查看器打开的文件信息
struct XlsxFileItem: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
}

/// 内嵌 XLSX 查看器（对应 Android XlsxViewerActivity）
/// - 按实际列数动态排版，列宽按表头/内容最长文本测量，等宽字体对齐
/// - 单号列（表头含「运单号」优先，其次「单号」，兜底第 0 列）支持一键复制全部
struct XlsxViewerScreen: View {
    let item: XlsxFileItem
    @ObservedObject private var toast = ToastCenter.shared
    @Environment(\.dismiss) private var dismiss

    @State private var sheet: XlsxSheet?
    @State private var loading = true
    @State private var failed = false
    @State private var columnWidths: [CGFloat] = []
    @State private var codeCol = 0
    @State private var isYundanCol = false
    @State private var codes: [String] = []

    private var colCount: Int {
        columnWidths.count
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if loading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在解析表格...")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failed || sheet == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 42))
                            .foregroundColor(.secondary)
                        Text("解析失败，文件格式不支持")
                            .font(.system(size: 15))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let sheet = sheet {
                    VStack(spacing: 4) {
                        Text(isYundanCol ? "（运单号 \(codes.count) 个）" : "（邮件单号 \(codes.count) 个）")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                        Button {
                            copyAllCodes()
                        } label: {
                            Text("（点击复制全部单号）")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.blue)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 6)

                    Divider()

                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            rowView(sheet.headers, isHeader: true, rowIndex: 0)
                            Divider()
                            ForEach(Array(sheet.rows.enumerated()), id: \.offset) { index, row in
                                rowView(row, isHeader: false, rowIndex: index)
                                Divider()
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 12)
                    }
                    .background(Color(uiColor: .systemBackground))
                    .background(ScrollBounceLock())
                }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear { load() }
        .toast()
    }

    private func load() {
        let url = item.url
        DispatchQueue.global(qos: .userInitiated).async {
            let parsed = XlsxParser.parse(url: url)
            DispatchQueue.main.async {
                guard let parsed = parsed else {
                    loading = false
                    failed = true
                    toast.show("解析失败，文件格式不支持")
                    return
                }
                let count = max(parsed.headers.count, parsed.rows.map { $0.count }.max() ?? 0)
                guard count > 0 else {
                    loading = false
                    failed = true
                    toast.show("表格无数据")
                    return
                }

                // 单号列定位：表头含「运单号」→ 其次含「单号」→ 兜底第 0 列
                var codeIdx = parsed.headers.firstIndex(where: { $0.contains("运单号") }) ?? -1
                if codeIdx < 0 { codeIdx = parsed.headers.firstIndex(where: { $0.contains("单号") }) ?? -1 }
                if codeIdx < 0 { codeIdx = 0 }
                let isYundan = (parsed.headers.indices.contains(codeIdx) && parsed.headers[codeIdx].contains("运单号"))

                let extractedCodes: [String] = parsed.rows.compactMap { row in
                    guard row.indices.contains(codeIdx) else { return nil }
                    let value = row[codeIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty ? nil : value
                }

                // 动态列宽：15pt 等宽字体实测最长文本 + 10pt 内边距
                let boldFont = UIFont.monospacedSystemFont(ofSize: 15, weight: .bold)
                let normalFont = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
                var widths = [CGFloat](repeating: 0, count: count)
                for col in 0..<count {
                    let header = parsed.headers.indices.contains(col) ? parsed.headers[col] : ""
                    var maxWidth = measure(header, font: boldFont)
                    for row in parsed.rows {
                        let value = row.indices.contains(col) ? row[col] : ""
                        maxWidth = max(maxWidth, measure(value, font: normalFont))
                    }
                    widths[col] = ceil(maxWidth) + 10
                }

                self.sheet = parsed
                self.columnWidths = widths
                self.codeCol = codeIdx
                self.isYundanCol = isYundan
                self.codes = extractedCodes
                self.loading = false
            }
        }
    }

    private func measure(_ text: String, font: UIFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func rowView(_ values: [String], isHeader: Bool, rowIndex: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<colCount, id: \.self) { col in
                let text = col < values.count ? values[col] : ""
                let isWeight = !isHeader && col == weightColumnIndex()
                Text(text)
                    .font(.system(size: 15, weight: isHeader ? .bold : .regular, design: .monospaced))
                    .foregroundColor(Color(uiColor: .label))
                    .lineLimit(1)
                    .frame(width: columnWidths[col], alignment: isWeight ? .trailing : .leading)
                    .padding(.vertical, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowIndex % 2 == 0 ? Color.clear : Color(uiColor: .secondarySystemBackground).opacity(0.35))
    }

    private func weightColumnIndex() -> Int {
        guard let sheet = sheet else { return -1 }
        return sheet.headers.firstIndex(where: { $0.contains("重量") }) ?? -1
    }

    private func copyAllCodes() {
        guard !codes.isEmpty else {
            toast.show("没有可复制的单号")
            return
        }
        UIPasteboard.general.string = codes.joined(separator: "\n")
        if isYundanCol {
            toast.show("已复制运单号 \(codes.count) 个")
        } else {
            toast.show("已复制 \(codes.count) 个单号")
        }
    }
}

/// 关闭 XLSX 表格 ScrollView 的回弹/过界拖动，限制上下拉时整页跟动；
/// 只作用于所在 ScrollView，不影响 App 其他列表。
private struct ScrollBounceLock: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async { Self.configure(from: view) }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async { Self.configure(from: uiView) }
    }

    private static func configure(from view: UIView) {
        var current = view.superview
        while let v = current {
            if let scroll = v as? UIScrollView {
                scroll.bounces = false
                scroll.alwaysBounceVertical = false
                scroll.alwaysBounceHorizontal = false
                scroll.isDirectionalLockEnabled = true
                break
            }
            current = v.superview
        }
    }
}
