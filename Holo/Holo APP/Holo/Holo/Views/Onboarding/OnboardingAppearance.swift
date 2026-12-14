#if os(iOS)
import SwiftUI

struct OnboardingAppearance: View {
    @ObservedObject var coordinator: OnboardingDoorFlowCoordinator
    @State private var selected = HomeTemplateManager.shared.currentStyle
    @State private var hour: Int?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        JourneyColumn {
            HStack {
                Text("首页外观").font(.footnote).foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Button("跳过") { coordinator.finishAppearance(nil) }.frame(minHeight: 44)
            }
            VStack(spacing: 8) {
                Text("选一个喜欢的首页").font(.journeyTitle)
                Text("以后也可以在「个人 → 外观」里更换").font(.footnote)
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer(minLength: 0)
                JourneyDial(style: selected, hour: hour, caption: String(localized: "查看今天"), scale: 1.15)
                    .id(selected).transition(.opacity).frame(minHeight: 278)
                    .padding(.bottom, 12)
                Text(selected.displayName).font(.system(size: 22, weight: .semibold, design: .serif))
                Text(selected.subtitle).font(.footnote).foregroundStyle(Color.holoToolTextSecondary)
                if selected == .classic {
                    Text("总进度　·　习惯　·　任务").font(.footnote).frame(height: 44)
                } else {
                    HStack {
                        ForEach([nil, 6, 18, 21] as [Int?], id: \.self) { value in
                            Button(value.map { String(format: "%02d:00", $0) } ?? String(localized: "此刻")) {
                                hour = value
                            }.frame(minWidth: 52, minHeight: 44).font(.footnote)
                                .foregroundStyle(hour == value ? Color.holoToolAction : .holoToolTextSecondary)
                                .accessibilityAddTraits(hour == value ? .isSelected : [])
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    ForEach(HomeTemplateStyle.allCases) { style in
                        styleButton(style)
                    }
                }
            }.frame(maxWidth: .infinity).multilineTextAlignment(.center)
            JourneyAction(label: "选好了，进入 Holo") { coordinator.finishAppearance(selected) }
                .accessibilityIdentifier("onboarding.appearance.apply")
        }
    }
    private func styleButton(_ style: HomeTemplateStyle) -> some View {
        let chosen = style == selected
        return Button {
            withAnimation(reduced ? nil : .easeInOut(duration: 0.25)) { selected = style }
        } label: {
            VStack(spacing: 6) {
                DailyKanbanEntryButton.homeTemplateThumbnail(style, isSelected: chosen)
                Text(style.displayName.components(separatedBy: " · ").first ?? style.displayName).font(.footnote)
            }.padding(.vertical, 10).frame(maxWidth: .infinity)
                .background(chosen ? Color.holoPrimary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(chosen ? Color.holoToolAction : .holoToolBorder))
                .overlay(alignment: .topTrailing) {
                    if chosen { Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(Color.holoToolAction).padding(6) }
                }
        }.buttonStyle(HoloPressStyle()).accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("onboarding.style." + style.rawValue)
    }
}
#endif
