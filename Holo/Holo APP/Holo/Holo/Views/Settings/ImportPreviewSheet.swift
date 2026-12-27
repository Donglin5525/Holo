//
//  ImportPreviewSheet.swift
//  Holo
//
//  导入预览弹窗 — 显示解析结果、字段映射、分类匹配、解析警告
//  用户确认后执行批量导入
//

import SwiftUI

// MARK: - ImportPreviewSheet

/// 导入预览弹窗
struct ImportPreviewSheet: View {

    @Environment(\.dismiss) var dismiss
    @StateObject private var viewModel: ImportPreviewViewModel

    init(fileURL: URL, onComplete: @escaping (BatchImportResult) -> Void) {
        _viewModel = StateObject(wrappedValue: ImportPreviewViewModel(
            fileURL: fileURL,
            onComplete: onComplete,
            dismiss: { @MainActor in /* placeholder, replaced by environment */ }
        ))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 顶部信息栏
                headerSection

                Divider()

                if viewModel.isParsing {
                    VStack(spacing: HoloSpacing.md) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text("正在扫描文件...")
                            .holoText(.supporting)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let summary = viewModel.scanSummary {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: HoloSpacing.lg) {
                        // 检测结果卡片
                        detectionCard(summary)

                        // 账单区块（AI 匹配 / 账户映射 / 疑似重复；仅账单文件显示）
                        BillImportSection(viewModel: viewModel)

                        // 分期识别区块（自动归组 + 疑似组确认；有识别结果时显示）
                        if let installmentInfo = viewModel.installmentScanInfo {
                            InstallmentImportSection(viewModel: viewModel, info: installmentInfo)
                        }

                        // 字段映射（可点击编辑）——备份没有「列」可映射
                        if !viewModel.isBackupImport {
                            mappingSection(summary)
                        }

                        // 解析警告（blocking + advisory）
                        if !viewModel.parseWarnings.isEmpty {
                            parseWarningSection
                        }

                        // 分类导入计划——备份的「新建 / 复用」在检测结果卡片里按账户、分类、项目分行显示
                        if !viewModel.isBackupImport {
                            categoryMatchSection
                        }

                        // 数据预览（前 5 行）
                        previewSection(summary)

                        // 解析错误
                        if !viewModel.topFailures.isEmpty {
                            warningSection
                        }
                    }
                    .padding(HoloSpacing.lg)
                }
                } else if case .failed(let message) = viewModel.progress {
                    // 读取 / 导入失败：把原因说出来。此前没有这一支，文件读不出来时页面会一直停在「准备中...」
                    VStack(spacing: HoloSpacing.md) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundColor(.holoToolWarning)
                        Text(message)
                            .holoText(.supporting)
                            .foregroundColor(.holoToolTextSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, HoloSpacing.lg)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: HoloSpacing.md) {
                        ProgressView()
                        Text("准备中...")
                            .holoText(.supporting)
                            .foregroundColor(.holoToolTextSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // 底部按钮
                bottomActions
            }
            .background(Color.holoToolBackground)
            #if canImport(UIKit)
            .navigationBarHidden(true)
            #endif
            .swipeBackToDismiss { dismiss() }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            viewModel.performScan()
        }
        .sheet(isPresented: $viewModel.showFieldMappingEditor) {
            if let summary = viewModel.scanSummary {
                FieldMappingEditor(
                    headers: summary.headers,
                    currentMapping: viewModel.fieldMapping,
                    onSave: { mapping in
                        viewModel.updateFieldMapping(mapping)
                        viewModel.showFieldMappingEditor = false
                    },
                    onCancel: {
                        viewModel.showFieldMappingEditor = false
                    }
                )
            }
        }
    }

    // MARK: - 顶部信息栏

    private var headerSection: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 32, height: 32)
                    .background(Color.holoToolBackground)
                    .clipShape(Circle())
            }

            Spacer()

            Text("导入预览")
                .font(.holoHeading)
                .foregroundColor(.holoToolText)

            Spacer()

            Color.clear.frame(width: 32, height: 32)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.vertical, HoloSpacing.md)
    }

    // MARK: - 检测结果

    private func detectionCard(_ summary: ImportScanSummary) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.holoPrimary)
                Text("检测结果")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.holoToolText)
            }

            VStack(spacing: 8) {
                infoRow(label: String(localized: "文件名"), value: summary.fileName)
                infoRow(label: String(localized: "识别格式"), value: summary.detectedTemplate.rawValue)
                infoRow(label: String(localized: "总行数"), value: String(localized: "\(summary.totalRows) 条记录"))
                if let backup = summary.backup {
                    backupInfoRows(backup)
                }
                // 「可导入」= 实际将新增：扣掉库里已存在的 HOLO 交易、账单软检测默认跳过的行，与底部按钮是同一个数
                // （此前按「能解析的行数」算，重导同一文件时会同时出现「可导入 3 条」和按钮「导入 0 条」）
                infoRow(label: String(localized: "可导入"), value: String(localized: "\(viewModel.effectiveImportCount) 条"))
                let newCategoryCount = viewModel.categoryImportPlan.primaryCategoriesToCreate.count
                    + viewModel.categoryImportPlan.subCategoriesToCreate.count
                if newCategoryCount > 0 {
                    infoRow(label: String(localized: "将新建科目"), value: String(localized: "\(newCategoryCount) 个"))
                }
                if summary.failedCount > 0 {
                    infoRow(label: String(localized: "跳过"), value: String(localized: "\(summary.failedCount) 条（格式异常）"))
                }
                let blockedCount = viewModel.blockingWarnings.filter { $0.isBlocking }.count
                if blockedCount > 0 {
                    infoRow(label: String(localized: "待确认"), value: String(localized: "\(blockedCount) 条（日期解析失败）"))
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .shadow(color: .black.opacity(0.04), radius: 4, x: 0, y: 2)
    }

    /// 备份专属：账户 / 分类 / 项目的去向与小票张数（与导入落库同一个判定，数字即结果）
    @ViewBuilder
    private func backupInfoRows(_ backup: BackupScanInfo) -> some View {
        infoRow(
            label: String(localized: "账户"),
            value: String(localized: "新建 \(backup.accountsToCreate) · 按备份更新 \(backup.accountsToAdopt) · 复用 \(backup.accountsToReuse)")
        )
        infoRow(
            label: String(localized: "分类"),
            value: String(localized: "新建 \(backup.categoriesToCreate) · 复用 \(backup.categoriesToReuse)")
        )
        if backup.projectsToCreate > 0 {
            infoRow(label: String(localized: "财务项目"), value: String(localized: "新建 \(backup.projectsToCreate) 个"))
        }
        if backup.receiptCount > 0 {
            infoRow(
                label: String(localized: "小票图片"),
                value: backup.receiptImagesAvailable == backup.receiptCount
                    ? String(localized: "\(backup.receiptCount) 张")
                    : String(localized: "\(backup.receiptImagesAvailable) / \(backup.receiptCount) 张")
            )
        }
    }

    /// 信息行
    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .holoText(.metadata)
                .foregroundColor(.holoToolTextSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.holoToolText)
        }
    }

    // MARK: - 字段映射

    private func mappingSection(_ summary: ImportScanSummary) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.holoPrimary)
                Text("字段映射")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.holoToolText)

                Spacer()

                Button {
                    viewModel.showFieldMappingEditor = true
                } label: {
                    Text("编辑")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.holoPrimary)
                }
            }

            VStack(spacing: 6) {
                mappingRow(String(localized: "日期"), index: viewModel.fieldMapping.dateIndex, headers: summary.headers)
                mappingRow(String(localized: "类型"), index: viewModel.fieldMapping.typeIndex, headers: summary.headers)
                mappingRow(String(localized: "金额"), index: viewModel.fieldMapping.amountIndex, headers: summary.headers)
                mappingRow(String(localized: "一级分类"), index: viewModel.fieldMapping.primaryCategoryIndex, headers: summary.headers)
                mappingRow(String(localized: "二级分类"), index: viewModel.fieldMapping.subCategoryIndex, headers: summary.headers)
                mappingRow(String(localized: "账户"), index: viewModel.fieldMapping.accountIndex, headers: summary.headers)
                mappingRow(String(localized: "备注"), index: viewModel.fieldMapping.noteIndex, headers: summary.headers)
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .shadow(color: .black.opacity(0.04), radius: 4, x: 0, y: 2)
    }

    /// 映射行：HOLO 字段 → CSV 列名
    private func mappingRow(_ holoField: String, index: Int?, headers: [String]) -> some View {
        HStack {
            Text(holoField)
                .holoText(.metadata)
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 60, alignment: .leading)

            Image(systemName: "arrow.right")
                .holoText(.metadata)
                .foregroundColor(.holoToolTextSecondary.opacity(0.5))

            if let idx = index, idx < headers.count {
                Text(headers[idx])
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.holoPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.holoPrimary.opacity(0.08))
                    .clipShape(Capsule())
            } else {
                Text("未映射")
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary.opacity(0.5))
                    .italic()
            }

            Spacer()
        }
    }

    // MARK: - 解析警告

    private var parseWarningSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            ForEach($viewModel.parseWarnings) { $warning in
                HStack(spacing: 8) {
                    Image(systemName: warning.isBlocking ? "exclamationmark.triangle.fill" : "info.circle")
                        .holoText(.supporting)
                        .foregroundColor(warning.isBlocking ? .red : .orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(warning.message)
                            .holoText(.metadata)
                            .foregroundColor(.holoToolText)

                        if warning.isBlocking && !warning.isConfirmed {
                            Button {
                                warning.isConfirmed = true
                                viewModel.confirmAllDateFallbacks()
                            } label: {
                                Text("确认全部使用今天日期")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.holoPrimary)
                            }
                        }
                    }

                    Spacer()
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolWarning.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    // MARK: - 分类导入计划

    private var categoryMatchSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            // 标题
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.holoPrimary)
                Text("科目导入计划")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.holoToolText)
            }

            // 导入统计
            HStack(spacing: HoloSpacing.md) {
                matchStatBadge(label: String(localized: "已存在"), count: viewModel.matchStats.exact, color: .green)
                matchStatBadge(label: String(localized: "新一级"), count: viewModel.categoryImportPlan.primaryCategoriesToCreate.count, color: .blue)
                matchStatBadge(label: String(localized: "新二级"), count: viewModel.categoryImportPlan.subCategoriesToCreate.count, color: .orange)
            }

            // 将新建的一级分类（最多展示 10 个）
            let primaries = viewModel.categoryImportPlan.primaryCategoriesToCreate.prefix(10)
            if !primaries.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("将新建的一级分类")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                    ForEach(Array(primaries.enumerated()), id: \.offset) { _, desc in
                        HStack(spacing: 4) {
                            Image(systemName: "questionmark.folder.fill")
                                .holoText(.metadata)
                                .foregroundColor(.blue)
                            Text(desc.normalizedPrimaryName)
                                .holoText(.metadata)
                                .foregroundColor(.holoToolText)
                            Text("（\(typeLabel(desc.typeRaw))）")
                                .holoText(.metadata)
                                .foregroundColor(.holoToolTextSecondary)
                        }
                    }
                }
            }

            // 将新建的二级分类（最多展示 10 个）
            let subs = viewModel.categoryImportPlan.subCategoriesToCreate.prefix(10)
            if !subs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("将新建的二级分类")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                    ForEach(Array(subs.enumerated()), id: \.offset) { _, desc in
                        HStack(spacing: 4) {
                            Image(systemName: "questionmark.circle.fill")
                                .holoText(.metadata)
                                .foregroundColor(.holoToolWarning)
                            Text("\(desc.normalizedPrimaryName) / \(desc.normalizedSubName ?? "")")
                                .holoText(.metadata)
                                .foregroundColor(.holoToolText)
                        }
                    }
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .shadow(color: .black.opacity(0.04), radius: 4, x: 0, y: 2)
    }

    /// 匹配统计徽章
    private func matchStatBadge(label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(label) \(count)")
                .holoText(.metadata)
                .foregroundColor(.holoToolTextSecondary)
        }
    }

    /// 交易类型中文标签
    private func typeLabel(_ raw: String) -> String {
        TransactionType(rawValue: raw) == .income ? String(localized: "收入") : String(localized: "支出")
    }

    // MARK: - 数据预览

    private func previewSection(_ summary: ImportScanSummary) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: "eye")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.holoPrimary)
                Text("数据预览（前 \(summary.sampleRows.count) 条）")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.holoToolText)
            }

            // 横向可滚动的数据表
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(spacing: 0) {
                    // 表头行
                    HStack(spacing: 0) {
                        ForEach(summary.headers.indices, id: \.self) { i in
                            Text(summary.headers[i])
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.holoToolTextSecondary)
                                .frame(width: 80, alignment: .leading)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 4)
                        }
                    }
                    .background(Color.holoToolBackground)

                    Divider()

                    // 数据行（最多 5 行）
                    ForEach(Array(summary.sampleRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 0) {
                            ForEach(row.indices, id: \.self) { j in
                                Text(row[j])
                                    .holoText(.metadata)
                                    .foregroundColor(.holoToolText)
                                    .frame(width: 80, alignment: .leading)
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 4)
                                    .lineLimit(1)
                            }
                        }
                        Divider()
                    }
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .shadow(color: .black.opacity(0.04), radius: 4, x: 0, y: 2)
    }

    // MARK: - 警告信息

    private var warningSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolWarning)
                Text("\(viewModel.failedCount) 条记录将被跳过")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.holoToolWarning)
            }

            // 最多展示前 5 条错误
            ForEach(Array(viewModel.topFailures.prefix(5).enumerated()), id: \.offset) { _, failure in
                Text("第 \(failure.index) 行：\(failure.error)")
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)
            }

            if viewModel.topFailures.count > 5 {
                Text("...还有 \(viewModel.topFailures.count - 5) 条")
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolWarning.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    // MARK: - 底部按钮

    private var bottomActions: some View {
        VStack(spacing: 0) {
            Divider()

            HStack(spacing: HoloSpacing.md) {
                // 取消按钮
                Button { dismiss() } label: {
                    Text("取消")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Color.holoToolSurface)
                        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
                        .overlay(
                            RoundedRectangle(cornerRadius: HoloRadius.lg)
                                .stroke(Color.holoDivider, lineWidth: 1)
                        )
                }

                // 开始导入按钮
                Button { viewModel.performImport() } label: {
                    HStack {
                        if viewModel.isImporting {
                            ProgressView()
                                .tint(.white)
                                .padding(.trailing, 4)
                        }
                        Text(viewModel.importButtonText)
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(viewModel.canImport ? Color.holoPrimary : Color.holoToolTextSecondary.opacity(0.3))
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
                }
                .disabled(!viewModel.canImport)
            }
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.vertical, HoloSpacing.md)
        }
        .background(Color.holoToolSurface)
    }
}
