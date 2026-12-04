//
//  PersonalMemorySettingsView.swift
//  Holo
//
//  用户管理 Holo 记忆方式的统一入口。
//

import SwiftUI

struct PersonalMemorySettingsView: View {
    @ObservedObject private var memorySettings = HoloMemorySettings.shared
    /// 跳转记忆长廊：跨模块路由必须由宿主接线（跳转类回调不设默认空值，漏接=编译不过）
    let onOpenMemoryGallery: () -> Void

    init(onOpenMemoryGallery: @escaping () -> Void) {
        self.onOpenMemoryGallery = onOpenMemoryGallery
    }

    var body: some View {
        if HoloUIRollout.isPersonalV3Enabled() {
            PersonalMemorySettingsPaperView(onOpenMemoryGallery: onOpenMemoryGallery)
        } else {
            legacyBody
        }
    }

    private var legacyBody: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: HoloSpacing.xl) {
                memoryControlsSection
                memoryManagementSection
            }
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.vertical, HoloSpacing.md)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle("长期记忆")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var memoryControlsSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            sectionTitle(String(localized: "Holo 如何记住你"), icon: "brain.head.profile")

            VStack(spacing: 0) {
                memoryToggleRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: String(localized: "自动形成记忆"),
                    subtitle: memorySettings.automaticMemoryEnabled
                        ? String(localized: "从你的数据变化中整理值得记住的内容")
                        : String(localized: "关闭后不再形成新记忆"),
                    isOn: $memorySettings.automaticMemoryEnabled
                )

                Divider()
                    .padding(.leading, 56)

                memoryToggleRow(
                    icon: "text.bubble",
                    title: String(localized: "记忆辅助回答"),
                    subtitle: memorySettings.memoryAssistedAnsweringEnabled
                        ? String(localized: "HoloAI 会结合已记住的信息理解你")
                        : String(localized: "关闭后回答不会读取已有记忆"),
                    isOn: $memorySettings.memoryAssistedAnsweringEnabled
                )
            }
            .background(Color.holoToolSurface)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))

            Text("关闭开关不会删除已有记忆，你仍可随时查看或管理。")
                .font(.holoTinyLabel)
                .foregroundColor(.holoToolTextSecondary)
        }
    }

    private var memoryManagementSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            sectionTitle(String(localized: "记忆内容"), icon: "list.bullet.rectangle")

            Button(action: onOpenMemoryGallery) {
                HStack(spacing: HoloSpacing.md) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.holoPrimary.opacity(0.1))
                            .frame(width: 40, height: 40)

                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(.holoPrimary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("进入记忆长廊")
                            .font(.holoBody)
                            .foregroundColor(.holoToolText)
                        Text("统一查看、纠正或删除 Holo 记住的内容")
                            .holoText(.metadata)
                            .foregroundColor(.holoToolTextSecondary)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary.opacity(0.5))
                }
                .padding(HoloSpacing.md)
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            }
            .buttonStyle(.plain)

            Text("普通记忆可随你的 iCloud 在设备间同步；健康相关记忆只保存在本机。")
                .font(.holoTinyLabel)
                .foregroundColor(.holoToolTextSecondary)
        }
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: HoloSpacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundColor(.holoPrimary)
            Text(title)
                .font(.holoBody)
                .fontWeight(.semibold)
                .foregroundColor(.holoToolText)
        }
    }

    private func memoryToggleRow(
        icon: String,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: HoloSpacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.holoPrimary.opacity(0.1))
                    .frame(width: 40, height: 40)

                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.holoPrimary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.holoBody)
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Text(subtitle)
                    .holoText(.metadata)
                    .foregroundColor(.holoToolTextSecondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            Spacer(minLength: HoloSpacing.sm)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(.holoPrimary)
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.vertical, 12)
    }
}

#Preview {
    NavigationStack {
        PersonalMemorySettingsView(onOpenMemoryGallery: {})
    }
}
