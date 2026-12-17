//
//  PersonalPaperPage.swift
//  Holo
//
//  个人页纸本版内容（2026-12-02 R2 A1 文档式）：弱化资料行 + 深墨 Plus 入口块（保留金线麦穗徽章）
//  + 「我的内容」「让 Holo 了解你」两组属性行。对齐统一页头 HoloPageHeader。
//

import SwiftUI

struct PersonalPaperPage: View {
    @ObservedObject private var profileService = HoloProfileService.shared
    @ObservedObject private var memorySettings = HoloMemorySettings.shared
    @ObservedObject private var growthService = HoloGrowthService.shared
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @AppStorage(UserDisplayNameSettings.displayNameKey) private var userName: String = UserDisplayNameSettings.fallbackDisplayName

    var memoryInboxSummary: String
    var activeGoalCount: Int
    var selectedSplitPaneId: String? = nil
    let onClose: () -> Void
    let onOpenProfileEditor: () -> Void
    let onOpenUserProfileEditor: () -> Void
    let onOpenGoalList: () -> Void
    @ViewBuilder let membershipDestination: () -> AnyView
    @ViewBuilder let memoryDestination: () -> AnyView
    var onOpenMembership: (() -> Void)? = nil
    var onOpenMemory: (() -> Void)? = nil
    let onOpenGrowth: () -> Void
    let onOpenWeeklyReview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            profileLine
                .padding(.top, 2)

            Group {
                if let onOpenMembership {
                    Button(action: onOpenMembership) {
                        PersonalPlusEntry(isPlusActive: entitlementState.isPlusActive)
                    }
                } else {
                    NavigationLink {
                        membershipDestination()
                    } label: {
                        PersonalPlusEntry(isPlusActive: entitlementState.isPlusActive)
                    }
                }
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier("personal.membership")
            .padding(.top, 20)

            HoloSectionLabel(text: "我的内容")
                .padding(.top, 26)
            HoloPropertyList {
                HoloPropertyRow(
                    title: "我的目标",
                    value: PersonalPageSummary.goalsValue(activeCount: activeGoalCount),
                    action: onOpenGoalList
                )
                .modifier(PersonalSplitRowHighlight(isSelected: selectedSplitPaneId == "goals"))
                .accessibilityIdentifier("personal.goals")

                Group {
                    if let onOpenMemory {
                        Button(action: onOpenMemory) {
                            HoloPropertyRow(
                                title: "Holo 记住的你",
                                value: PersonalPageSummary.memoryValue(
                                    automaticEnabled: memorySettings.automaticMemoryEnabled,
                                    assistedEnabled: memorySettings.memoryAssistedAnsweringEnabled,
                                    inboxSummary: memoryInboxSummary
                                )
                            )
                        }
                    } else {
                        NavigationLink {
                            memoryDestination()
                        } label: {
                            HoloPropertyRow(
                                title: "Holo 记住的你",
                                value: PersonalPageSummary.memoryValue(
                                    automaticEnabled: memorySettings.automaticMemoryEnabled,
                                    assistedEnabled: memorySettings.memoryAssistedAnsweringEnabled,
                                    inboxSummary: memoryInboxSummary
                                )
                            )
                        }
                    }
                }
                .buttonStyle(HoloPressStyle())
                .modifier(PersonalSplitRowHighlight(isSelected: selectedSplitPaneId == "memory"))
                .accessibilityIdentifier("personal.memory")

                Button(action: onOpenGrowth) {
                    growthRow
                }
                .buttonStyle(HoloPressStyle())
                .modifier(PersonalSplitRowHighlight(isSelected: selectedSplitPaneId == "growth"))
                .accessibilityIdentifier("personal.growth")

                HoloPropertyRow(title: "每周回顾", action: onOpenWeeklyReview)
                    .modifier(PersonalSplitRowHighlight(isSelected: selectedSplitPaneId == "weeklyReview"))
                    .accessibilityIdentifier("personal.weeklyReview")
            }

            HoloSectionLabel(text: "让 Holo 了解你")
                .padding(.top, 26)
            HoloPropertyList {
                HoloPropertyRow(
                    title: "个人档案",
                    value: PersonalPageSummary.profileValue(hasProfile: profileService.hasProfile),
                    action: onOpenProfileEditor
                )
                .modifier(PersonalSplitRowHighlight(isSelected: selectedSplitPaneId == "aiProfile"))
                .accessibilityIdentifier("personal.aiProfile")
            }

            if PersonalPageSummary.showsGrowHint(
                nicknameSet: UserDisplayNameSettings.isDisplayNameSet(userName),
                activeGoalCount: activeGoalCount,
                hasProfile: profileService.hasProfile,
                recordedDays: growthService.snapshot?.recordedDays
            ) {
                Text("这里会慢慢长出你的样子。")
                    .font(.holoEditorialSerifFixed(size: 15))
                    .foregroundStyle(Color.holoInkSoft)
                    .lineSpacing(12)
                    .padding(.top, 24)
            }
        }
        .padding(.bottom, 34)
    }

    // MARK: - 资料行（弱化，无头像无印章）

    private var profileLine: some View {
        let line = PersonalPageSummary.nicknameLine(rawName: userName)
        return Button {
            onOpenUserProfileEditor()
        } label: {
            HStack(spacing: 4) {
                Text(line.lead)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("\u{3000}")
                    .font(.system(size: 13.5))
                    .accessibilityHidden(true)
                Text(line.action)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.holoInkSoft)
                    .layoutPriority(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .padding(.vertical, -12)
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityIdentifier("personal.profile")
        .accessibilityElement(children: .combine)
    }

    // MARK: - 我的积累（右侧衬线大数字，借 A3 手法）

    @ViewBuilder
    private var growthRow: some View {
        switch PersonalPageSummary.growthValue(recordedDays: growthService.snapshot?.recordedDays) {
        case .hidden:
            HoloPropertyRow(title: "我的积累")
        case .empty:
            HoloPropertyRow(title: "我的积累", value: String(localized: "还没开始"))
        case .days(let days):
            HoloPropertyRow(title: "我的积累", showsChevron: false) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("记录")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Text("\(days)")
                        .font(.holoEditorialSerifFixed(size: 20))
                        .foregroundStyle(Color.holoInkDeep)
                    Text("天")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color.holoInkSoft)
                        .padding(.leading, 5)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

private struct PersonalSplitRowHighlight: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        content.holoMacSplitRowSelected(isSelected)
        #else
        content
        #endif
    }
}
