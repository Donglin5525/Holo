import SwiftUI

// Shared by appearance settings and the first-run picker.
extension DailyKanbanEntryButton {
    @ViewBuilder
    static func homeTemplateThumbnail(_ style: HomeTemplateStyle, isSelected: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: HoloRadius.sm)
                .fill(isSelected ? Color.holoPrimary.opacity(0.09) : Color.holoToolInset)
                .frame(width: 44, height: 44)
                .overlay(
                    RoundedRectangle(cornerRadius: HoloRadius.sm)
                        .strokeBorder(isSelected ? Color.holoPrimary.opacity(0.45) : Color.clear, lineWidth: 0.8)
                )

            switch style {
            case .classic:
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [.holoPrimaryLight, .holoPrimary, .holoPrimaryDark],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 24, height: 24)
                    .overlay(Circle().stroke(Color.white.opacity(0.55), lineWidth: 1).frame(width: 14, height: 14))
            case .sundial:
                ZStack {
                    Circle()
                        .stroke(Color.holoAlmanacInk.opacity(0.32), style: StrokeStyle(lineWidth: 0.9, dash: [1.5, 2.5]))
                        .frame(width: 26, height: 26)
                    Circle()
                        .fill(Color.holoPaper)
                        .frame(width: 17, height: 17)
                        .overlay(Circle().stroke(Color.holoAlmanacInk.opacity(0.25), lineWidth: 0.6))
                    Capsule()
                        .fill(Color.holoAlmanacInk)
                        .frame(width: 1.2, height: 8)
                        .offset(y: -2.5)
                        .rotationEffect(.degrees(32))
                    Circle()
                        .fill(Color.holoPrimary)
                        .frame(width: 3, height: 3)
                }
            case .moonPhase:
                ZStack {
                    Circle()
                        .stroke(Color.holoAlmanacInk.opacity(0.24), lineWidth: 0.8)
                        .frame(width: 26, height: 26)
                    Circle()
                        .fill(Color.holoMoonShadowBase)
                        .frame(width: 16, height: 16)
                    Canvas { ctx, size in
                        let litPath = DailyKanbanEntryButton.lunarLitPath(
                            in: CGRect(origin: .zero, size: size),
                            phase: 0.38
                        )
                        ctx.fill(litPath, with: .color(Color.holoMoonLitBody))
                    }
                    .frame(width: 16, height: 16)
                    Circle()
                        .stroke(Color.holoAlmanacInk.opacity(0.22), lineWidth: 0.5)
                        .frame(width: 16, height: 16)
                    Circle()
                        .fill(Color.holoPrimary)
                        .frame(width: 2.8, height: 2.8)
                        .offset(y: -11)
                }
            }
        }
    }
}
