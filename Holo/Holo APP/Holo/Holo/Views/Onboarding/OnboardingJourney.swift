#if os(iOS)
import SwiftUI

struct OnboardingJourney: View {
    @ObservedObject var coordinator: OnboardingDoorFlowCoordinator
    @State private var page = 0
    @State private var day = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.holoToolBackground.ignoresSafeArea()
            RadialGradient(colors: [.holoInfo.opacity(0.09), .holoPrimaryLight.opacity(0.08), .clear],
                           center: UnitPoint(x: 0.48, y: 0.36), startRadius: 15, endRadius: 320)
                .ignoresSafeArea().allowsHitTesting(false)
            Group {
                switch coordinator.step {
                case .doors: intro
                case .done(let completion):
                    JourneyReceipt(coordinator: coordinator, completion: completion)
                case .appearance: OnboardingAppearance(coordinator: coordinator)
                case .name: OnboardingNameView(draft: $coordinator.nameDraft, onConfirm: coordinator.commitName)
                }
            }
            .frame(maxWidth: 480, maxHeight: 900)
            .padding(.horizontal, 25)
            .padding(.vertical, 8)
        }
        .foregroundStyle(Color.holoToolText)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: coordinator.step)
        .onAppear {
            if coordinator.reopened { page = 3 }
            coordinator.measure(coordinator.reopened ? .choices : .welcome)
        }
        .preferredColorScheme(DarkModeManager.shared.colorScheme)
    }

    private var intro: some View {
        JourneyColumn {
            HStack {
                if page == 0 {
                    Text(verbatim: "Holo").font(.system(size: 27, weight: .bold, design: .serif)).italic()
                } else {
                    Button { move(page - 1) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44, alignment: .leading)
                    }.accessibilityLabel("返回")
                }
                Spacer()
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(i == page ? Color.holoToolAction : .holoToolBorder)
                        .frame(width: i == page ? 19 : 5, height: 5)
                }
                Spacer()
                Button("先逛逛") { coordinator.chooseBrowseFirst() }
                    .font(.system(size: 14)).frame(minHeight: 44)
                    .accessibilityIdentifier("onboarding.skip")
            }
            Group {
                switch page {
                case 0: JourneyWelcome()
                case 1: JourneyExample()
                case 2: JourneyInsights(day: $day, coordinator: coordinator)
                default: doors
                }
            }.id(page).transition(.opacity)
            Spacer(minLength: 12)
            JourneyAction(label: primaryLabel) {
                if page == 3 { coordinator.measure(.reading); coordinator.selectDoor(.habit, readingExample: true) }
                else { move(page + 1) }
            }
            if page < 2 {
                Button(page == 0 ? "直接记一条" : "直接试试") { move(3) }
                    .buttonStyle(HoloGhostLinkButtonStyle()).frame(maxWidth: .infinity)
            } else if page == 3 {
                Button("以后再记") { coordinator.chooseBrowseFirst() }.buttonStyle(HoloGhostLinkButtonStyle()).frame(maxWidth: .infinity)
            }
        }
    }

    private var primaryLabel: LocalizedStringKey {
        switch page {
        case 0: return "认识一下"
        case 1: return "看看一个月后"
        case 2: return "记下我的第一件事"
        default: return "试试「每天阅读 10 分钟」"
        }
    }

    private func move(_ next: Int) {
        let stages: [OnboardingDoorFlowCoordinator.JourneyStage] = [.welcome, .example, .insight, .choices]
        guard stages.indices.contains(next) else { return }
        coordinator.measure(stages[next])
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { page = next }
    }

    private var doors: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("轮到你了").font(.footnote).foregroundStyle(Color.holoToolAction)
            Text("从一件小事开始。").font(.journeyTitle)
            Text("挑一件此刻想记下的事。").foregroundStyle(Color.holoToolTextSecondary)
            Spacer(minLength: 14)
            door(.thought, "square.and.pencil", "写下一句话", "刚刚闪过的念头")
            HoloHairlineDivider()
            door(.money, "wallet.pass", "记一笔开销", "今天花了多少钱？")
            HoloHairlineDivider()
            door(.task, "checkmark.square", "添加一件待办", "明天别忘了什么？")
            HoloHairlineDivider()
            door(.habit, "leaf", "开始一个习惯", "给自己留十分钟")
            Spacer(minLength: 12)
        }
    }

    private func door(_ kind: HoloProductAnalytics.OnboardingDoorKind, _ icon: String,
                      _ title: LocalizedStringKey, _ hint: LocalizedStringKey) -> some View {
        Button { coordinator.selectDoor(kind) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).frame(width: 25).foregroundStyle(Color.holoToolAction)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.medium))
                    Text(hint).font(.footnote).foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.holoToolTextSecondary)
            }.padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(HoloPressStyle()).accessibilityIdentifier("onboarding.door." + kind.rawValue)
    }
}

extension Font {
    static var journeyTitle: Font { .system(size: 30, weight: .semibold, design: .serif) }
}

struct JourneyColumn<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 8, content: content)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
            }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
        }
    }
}

struct JourneyAction: View {
    let label: LocalizedStringKey
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 54)
                .overlay(alignment: .trailing) { Image(systemName: "arrow.right").padding(.trailing, 17) }
                .foregroundStyle(Color.holoToolOnAction)
                .background(LinearGradient(colors: [.holoPrimary, .holoToolAction], startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        }.buttonStyle(HoloPressStyle())
    }
}

struct JourneyDial: View {
    var style: HomeTemplateStyle = .moonPhase
    var hour: Int?
    var caption = String(localized: "从今天开始")
    var scale: CGFloat = 1
    var body: some View {
        DailyKanbanEntryButton(action: {}, previewStyle: style, previewHour: hour, previewCaption: caption)
            .fixedSize()
            .scaleEffect(style == .classic ? 0.94 : scale)
            .padding(.vertical, style == .classic ? 0 : 125 * (scale - 1))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct JourneyWelcome: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                JourneyDial(scale: 1.35)
                VStack {
                    bubble("cup.and.saucer", "咖啡 · ¥18", .leading, period: 2.1)
                    Spacer()
                    bubble("checkmark.square", "明晚去跑步", .trailing, period: 2.6)
                    Spacer()
                    bubble("moon", "喜欢今天的晚霞", .leading, period: 2.35)
                }.frame(height: 248).offset(y: -25)
            }.frame(maxWidth: .infinity, minHeight: 290, maxHeight: .infinity)
            Text("你好，我是 Holo。").font(.system(size: 34, weight: .semibold, design: .serif))
                .accessibilityIdentifier("onboarding.welcome")
            Text("把想法、开销和计划记在一起。\n日子久了，看见自己的变化。")
                .multilineTextAlignment(.center).lineSpacing(6).foregroundStyle(Color.holoToolTextSecondary)
        }.padding(.bottom, 18)
    }

    private func bubble(_ icon: String, _ text: LocalizedStringKey, _ alignment: Alignment, period: Double) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(Color.holoToolAction) }
            .font(.system(size: 13)).padding(.horizontal, 13).padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.holoToolBorder, lineWidth: 0.5))
            .frame(maxWidth: .infinity, alignment: alignment)
            .phaseAnimator(reduced ? [false] : [false, true]) { bubble, raised in
                let direction: CGFloat = alignment == .leading ? 1 : -1
                bubble.offset(x: raised ? direction * 4 : 0, y: (raised ? -7 : 7) * direction)
            } animation: { _ in .easeInOut(duration: period) }
    }
}

private struct JourneyExample: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var ready = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("一句话记录　·　示例").font(.footnote).foregroundStyle(Color.holoToolAction)
            Text("生活不用分开记。").font(.journeyTitle)
            Text("和 Holo 说说今天发生的事。").foregroundStyle(Color.holoToolTextSecondary)
            Spacer(minLength: 26)
            Text("“今晚打车回家花了 28 元，\n明天下班提醒我走路回家。”")
                .font(.system(size: 21, design: .serif)).lineSpacing(10)
            GeometryReader { geo in
                let count = max(1, Int(geo.size.width / 6))
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { i in
                        Capsule().fill(Color.holoPrimary).frame(width: 3, height: 5 + 30 * abs(sin(Double(i)*0.51) * sin(Double(i)*0.14)))
                            .frame(maxWidth: .infinity)
                            .scaleEffect(x: 1, y: ready ? 1 : 0.35)
                            .animation(reduced ? nil : .easeInOut(duration: 0.65).repeatForever().delay(Double(i%6)*0.09), value: ready)
                    }
                }.frame(height: 54)
            }.frame(height: 54)
            example("wallet.pass", "打车回家　¥28.00", "财务 · 交通", 0.4)
            HoloHairlineDivider()
            example("checkmark.square", "走路回家", "任务 · 明天下班", 0.8)
            Spacer(minLength: 20)
        }.onAppear { ready = true }
    }
    private func example(_ icon: String, _ title: LocalizedStringKey, _ label: LocalizedStringKey, _ delay: Double) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color.holoToolAction)
            VStack(alignment: .leading) {
                Text(title)
                Text(label).font(.footnote).foregroundStyle(Color.holoToolTextSecondary)
            }
        }.padding(.vertical, 6)
            .opacity(ready || reduced ? 1 : 0)
            .animation(reduced ? nil : .easeOut(duration: 0.4).delay(delay), value: ready)
    }
}
#endif
