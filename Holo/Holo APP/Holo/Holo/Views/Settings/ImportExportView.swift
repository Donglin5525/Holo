//
//  ImportExportView.swift
//  Holo
//
//  数据导入导出主视图 — 嵌入在 FinanceSettingsView 中
//  提供导出数据、导入数据、下载模板三个入口
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - ImportExportView

/// 导入导出功能入口视图（设置页内嵌）
struct ImportExportView: View {
    
    /// 是否显示导出选项 Sheet
    @State private var showExportSheet = false
    /// 是否显示文件选择器（导入）
    @State private var showFilePicker = false
    /// 导入用的 CSV 文件 URL（直接传给 ImportPreviewSheet 做流式扫描）
    @State private var importFileURL: URL? = nil
    /// 操作进行中提示
    @State private var isExporting = false
    /// 分享文件 URL
    @State private var shareFileURL: URL? = nil
    /// 错误提示
    @State private var errorMessage: String? = nil
    /// 是否显示错误弹窗
    @State private var showError = false
    /// 导入成功结果
    @State private var importResult: BatchImportResult? = nil
    /// 是否显示导入结果弹窗
    @State private var showImportResult = false
    /// 是否显示账单导出教程
    @State private var showBillTutorial = false
    
    var body: some View {
        HoloSettingsSection(title: "数据管理") {
            // 导出数据
            settingsRow(
                icon: "square.and.arrow.up",
                iconColor: .holoPrimary,
                title: String(localized: "导出数据"),
                subtitle: String(localized: "导出 CSV 表格或完整备份（JSON），可含小票图片")
            ) {
                showExportSheet = true
            }

            HoloSettingsDivider()

            // 导入数据
            settingsRow(
                icon: "square.and.arrow.down",
                iconColor: .holoSuccess,
                title: String(localized: "导入数据"),
                subtitle: String(localized: "支持 Holo 备份、微信、支付宝与银行账单文件")
            ) {
                showFilePicker = true
            }

            HoloSettingsDivider()

            // 如何导出账单（图文教程）
            settingsRow(
                icon: "questionmark.circle",
                iconColor: .holoInfo,
                title: String(localized: "如何导出账单"),
                subtitle: String(localized: "微信/支付宝/银行账单的导出步骤")
            ) {
                showBillTutorial = true
            }

            HoloSettingsDivider()

            // 下载导入模板
            settingsRow(
                icon: "doc.text",
                iconColor: .holoTextSecondary,
                title: String(localized: "下载导入模板"),
                subtitle: String(localized: "获取标准 CSV 模板文件")
            ) {
                downloadTemplate()
            }

            #if DEBUG
            // 开发环境：从沙箱 Documents 加载 CSV
            if let docURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
               FileManager.default.fileExists(atPath: docURL.appendingPathComponent("holo_import.csv").path) {
                HoloSettingsDivider()
                settingsRow(
                    icon: "flask",
                    iconColor: .orange,
                    title: String(localized: "加载测试数据"),
                    subtitle: String(localized: "从 Documents/holo_import.csv 导入")
                ) {
                    loadFromSandbox()
                }
            }
            #endif
        }
        // 文件选择器（导入）
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: ImportExportView.supportedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        // 错误提示
        .alert("操作失败", isPresented: $showError) {
            Button("确定") {}
        } message: {
            Text(errorMessage ?? String(localized: "未知错误"))
        }
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding, onDismiss: {
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        // 导出选项 Sheet
        .sheet(isPresented: $showExportSheet) {
            ExportOptionsSheet()
        }
        // 账单导出教程
        .sheet(isPresented: $showBillTutorial) {
            BillExportTutorialSheet()
        }
        // 导入预览 Sheet
        .sheet(isPresented: Binding(
            get: { importFileURL != nil },
            set: { if !$0 { importFileURL = nil } }
        )) {
            if let url = importFileURL {
                ImportPreviewSheet(fileURL: url) { batchResult in
                    importResult = batchResult
                    importFileURL = nil      // 关闭预览 sheet
                    showImportResult = true
                }
            }
        }
        // 分享 Sheet
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                ShareSheet(items: [url])
            }
        }
        // 导入结果 Sheet（含撤回入口）
        .sheet(isPresented: $showImportResult, onDismiss: {
            // 结果弹窗关闭后：刷新财务数据
            NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
        }) {
            if let result = importResult {
                ImportResultSheet(result: result) {
                    performUndo(batchId: result.batchId)
                }
            }
        }
        #endif
    }

    #if os(macOS)
    private enum MacImportExportSheet: Identifiable {
        case exportOptions
        case billTutorial
        case importPreview(URL)
        case shareFile(URL)
        case importResult

        var id: String {
            switch self {
            case .exportOptions: return "exportOptions"
            case .billTutorial: return "billTutorial"
            case .importPreview(let u): return "preview-\(u.absoluteString)"
            case .shareFile(let u): return "share-\(u.absoluteString)"
            case .importResult: return "importResult"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacImportExportSheet?> {
        Binding(
            get: {
                if showExportSheet { return .exportOptions }
                if showBillTutorial { return .billTutorial }
                if let url = importFileURL { return .importPreview(url) }
                if let url = shareFileURL { return .shareFile(url) }
                if showImportResult { return .importResult }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showExportSheet { showExportSheet = false; return }
                if showBillTutorial { showBillTutorial = false; return }
                if importFileURL != nil { importFileURL = nil; return }
                if shareFileURL != nil { shareFileURL = nil; return }
                if showImportResult { showImportResult = false; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacImportExportSheet) -> some View {
        switch sheet {
        case .exportOptions:
            ExportOptionsSheet()
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .billTutorial:
            BillExportTutorialSheet()
                .holoMacSheetContainer(minWidth: 480, idealWidth: 540, minHeight: 480, idealHeight: 560)
        case .importPreview(let url):
            ImportPreviewSheet(fileURL: url) { batchResult in
                importResult = batchResult
                importFileURL = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { showImportResult = true }
            }
            .holoMacSheetContainer(minWidth: 520, idealWidth: 600, minHeight: 500, idealHeight: 600)
        case .shareFile(let url):
            ShareSheet(items: [url])
                .holoMacSheetContainer(minWidth: 400, idealWidth: 460, minHeight: 340, idealHeight: 400)
        case .importResult:
            if let result = importResult {
                ImportResultSheet(result: result) {
                    performUndo(batchId: result.batchId)
                }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 420, idealHeight: 480)
            }
        }
    }
    #endif
    
    // MARK: - 设置行组件
    
    /// 通用设置行样式（外观统一走 HoloSettingsRow）
    private func settingsRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HoloSettingsRow(
                icon: icon,
                iconColor: iconColor,
                title: title,
                subtitle: subtitle
            ) {
                HoloSettingsChevron()
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    // MARK: - 操作方法

    /// 导入支持的文件类型：文本账单 + Excel + 压缩包 + Holo 备份（JSON）
    static var supportedImportTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .plainText, .spreadsheet, .json]
        let byExtension = ["csv", "txt", "tsv", "xlsx", "zip", "xls"]
            .compactMap { UTType(filenameExtension: $0) }
        types.append(contentsOf: byExtension)
        return types
    }

    /// 下载导入模板
    private func downloadTemplate() {
        let url = DataExportService.shared.generateImportTemplate()
        shareFileURL = url
    }

    /// 从沙箱 Documents 目录加载 CSV（调试用）
    private func loadFromSandbox() {
        guard let docURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let csvURL = docURL.appendingPathComponent("holo_import.csv")
        // 直接传 URL 给 ImportPreviewSheet，由它做流式扫描
        importFileURL = csvURL
    }

    /// 处理文件选择结果：账单文件先做预处理（zip 解压 / xlsx 转 CSV / xls 拦截引导）
    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // 开始安全访问（沙箱文件需要）
            guard url.startAccessingSecurityScopedResource() else {
                errorMessage = String(localized: "无法访问所选文件")
                showError = true
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }

            // 把文件复制到临时目录（保留原扩展名），避免安全域引用在 sheet 生命周期内失效
            let ext = url.pathExtension.lowercased()
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("holo_import_\(UUID().uuidString).\(ext.isEmpty ? "csv" : ext)")
            do {
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try FileManager.default.removeItem(at: tempURL)
                }
                try FileManager.default.copyItem(at: url, to: tempURL)

                // 账单预处理链
                switch ext {
                case "zip":
                    importFileURL = try BillArchiveExtractor.extract(archiveURL: tempURL)
                case "xlsx":
                    importFileURL = try BillExcelReader.convertToCSV(url: tempURL)
                case "xls":
                    throw ImportError.invalidFormat(String(localized: "暂不支持 xls 老格式。请在电脑上用 Excel 打开后「另存为 .xlsx 或 .csv」，再导入。"))
                default:
                    importFileURL = tempURL
                }
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }

        case .failure(let error):
            errorMessage = String(localized: "选择文件失败：\(error.localizedDescription)")
            showError = true
        }
    }

    /// 撤回最近一次导入
    private func performUndo(batchId: UUID?) {
        guard let batchId else { return }
        Task {
            do {
                _ = try await FinanceRepository.shared.undoImportBatch(batchId: batchId)
            } catch let error as UndoBatchError {
                errorMessage = error.localizedDescription
                showError = true
            } catch {
                errorMessage = String(localized: "撤回失败：\(error.localizedDescription)")
                showError = true
            }
        }
    }
}

// MARK: - 导出选项 Sheet

/// 导出选项弹窗 — 选择格式和日期范围
struct ExportOptionsSheet: View {
    @Environment(\.dismiss) var dismiss
    
    @State private var selectedFormat: ExportFormat = .csv
    @State private var selectedRange: ExportDateRange = .all
    @State private var includeReceipts = false
    @State private var isExporting = false
    @State private var shareURL: URL? = nil
    @State private var errorMessage: String? = nil
    @State private var showError = false
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 头部：左上关闭 + 居中拖动指示条（此前无任何关闭口，只能下滑）
                ZStack {
                    Capsule()
                        .fill(Color.holoTextSecondary.opacity(0.3))
                        .frame(width: 36, height: 5)

                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.holoToolTextSecondary)
                                .frame(width: 34, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("关闭"))

                        Spacer()
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 12)
                .padding(.horizontal, 12)
                
                VStack(spacing: HoloSpacing.lg) {
                    // 格式选择
                    VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                        Text("导出格式")
                            .font(.holoHeading)
                            .foregroundColor(.holoTextPrimary)
                        
                        ForEach(ExportFormat.allCases) { format in
                            formatOption(format)
                        }
                    }
                    .padding(.horizontal, HoloSpacing.lg)
                    
                    // 日期范围
                    VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                        Text("日期范围")
                            .font(.holoHeading)
                            .foregroundColor(.holoTextPrimary)

                        // 使用 FlowLayout 式的标签
                        LazyVGrid(columns: [
                            GridItem(.flexible()),
                            GridItem(.flexible()),
                            GridItem(.flexible())
                        ], spacing: 8) {
                            ForEach(ExportDateRange.allCases.filter { $0 != .custom }) { range in
                                rangeTag(range)
                            }
                        }
                    }
                    .padding(.horizontal, HoloSpacing.lg)

                    // 小票图片
                    optionRow(
                        title: String(localized: "包含小票图片"),
                        subtitle: String(localized: "打包为 ZIP：账目数据 + 按日期命名的小票图片"),
                        isSelected: includeReceipts
                    ) {
                        includeReceipts.toggle()
                    }
                    .padding(.horizontal, HoloSpacing.lg)
                    
                    Spacer()
                    
                    // 导出按钮
                    Button {
                        performExport()
                    } label: {
                        HStack {
                            if isExporting {
                                ProgressView()
                                    .tint(.white)
                                    .padding(.trailing, 4)
                            }
                            Text(isExporting ? String(localized: "导出中...") : String(localized: "导出"))
                                .font(.system(size: 17, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Color.holoPrimary)
                        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
                    }
                    .disabled(isExporting)
                    .padding(.horizontal, HoloSpacing.lg)
                    .padding(.bottom, HoloSpacing.lg)
                }
            }
            .background(Color.holoBackground)
            #if canImport(UIKit)
            .navigationBarHidden(true)
            #endif
        }
        // 含裸 Spacer 撑满型布局，补全屏档避免大字号下导出按钮被挡住
        .presentationDetents([.height(545), .large])
        .presentationDragIndicator(.hidden)
        // 分享
        .sheet(isPresented: Binding(
            get: { shareURL != nil },
            set: { if !$0 { shareURL = nil } }
        )) {
            if let url = shareURL {
                ShareSheet(items: [url])
            }
        }
        .alert("导出失败", isPresented: $showError) {
            Button("确定") {}
        } message: {
            Text(errorMessage ?? String(localized: "未知错误"))
        }
    }
    
    /// 格式选项卡
    private func formatOption(_ format: ExportFormat) -> some View {
        optionRow(title: format.rawValue, subtitle: format.description, isSelected: selectedFormat == format) {
            selectedFormat = format
        }
    }

    /// 通用选项行（单选卡片样式；格式选择与小票图片开关共用）
    private func optionRow(title: String, subtitle: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.holoBody)
                        .foregroundColor(.holoTextPrimary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(.holoTextSecondary)
                }
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? .holoPrimary : .holoTextSecondary.opacity(0.3))
                    .font(.system(size: 20))
            }
            .padding(HoloSpacing.md)
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.md)
                    .fill(Color.holoCardBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: HoloRadius.md)
                            .stroke(isSelected ? Color.holoPrimary.opacity(0.3) : Color.clear, lineWidth: 1.5)
                    )
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    /// 日期范围标签
    private func rangeTag(_ range: ExportDateRange) -> some View {
        Button {
            selectedRange = range
        } label: {
            Text(range.rawValue)
                .font(.system(size: 14, weight: selectedRange == range ? .semibold : .medium))
                .foregroundColor(selectedRange == range ? .holoPrimary : .holoTextSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 18)
                        .fill(selectedRange == range ? Color.holoPrimary.opacity(0.1) : Color.holoCardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(selectedRange == range ? Color.holoPrimary.opacity(0.3) : Color.holoDivider, lineWidth: 1)
                )
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    /// 执行导出
    private func performExport() {
        isExporting = true
        Task {
            do {
                let url = try await DataExportService.shared.generateExportFile(
                    format: selectedFormat,
                    dateRange: selectedRange.dateRange,
                    includeReceipts: includeReceipts
                )
                shareURL = url
                // 产品埋点：导出文件生成成功即计（之后的分享面板去向不可知、不计）
                HoloProductAnalytics.shared.track(.exportPerformed, ["format": selectedFormat.rawValue.lowercased()])
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
            isExporting = false
        }
    }
}

// MARK: - ShareSheet（跨平台分享）

#if canImport(UIKit)
import UIKit

/// iOS: UIActivityViewController 的 SwiftUI 包装
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#elseif canImport(AppKit)
import AppKit

/// macOS: NSSharingServicePicker 的 SwiftUI 包装
struct ShareSheet: NSViewRepresentable {
    let items: [Any]

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // 在 macOS 上，分享功能需要在用户交互时触发
        // 使用 DispatchQueue 延迟执行以确保视图已完全加载
        DispatchQueue.main.async {
            if let window = nsView.window, let contentView = window.contentView {
                let picker = NSSharingServicePicker(items: items)
                picker.show(relativeTo: .zero, of: contentView, preferredEdge: .minY)
            }
        }
    }
}
#endif
