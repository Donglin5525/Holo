#if os(iOS)
import SwiftUI

struct JourneyReceipt: View {
    @ObservedObject var coordinator: OnboardingDoorFlowCoordinator
    let completion: OnboardingDoorCompletion
    @State private var preview = false
    @State private var exposed = false
    @State private var busy = false
    @State private var time = Date()
    @State private var failed = false
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var task: TodoTask? { coordinator.journeyTask }
    private var habit: Habit? {
        guard let id = completion.habitReminder?.habitId else { return nil }
        return HabitRepository.shared.findHabit(by: id)
    }
    private var hasTaskTime: Bool { task?.remindersArray.isEmpty == false }
    private var canOffer: Bool {
        guard coordinator.shouldShowNotificationPrimerOnDone else { return false }
        switch completion.door {
        case .habit:
            return completion.habitReminder?.usesCheckInReminderCopy == true && habit != nil && HabitReminderScheduler.shared.isEnabled
        case .task: return task != nil && (hasTaskTime || validTaskDay)
        case .money,.thought: return true
        default: return false
        }
    }

    private var validTaskDay: Bool {
        guard let due = task?.dueDate else { return true }
        return Calendar.current.startOfDay(for: due) > Calendar.current.startOfDay(for: Date())
    }
    private var afterDue: Bool {
        guard !hasTaskTime, let task, !task.isAllDay, let due = task.dueDate,
              let proposed = JourneyReminder.tomorrow(at: time) else { return false }
        return proposed > due
    }
    private var summary: String {
        switch completion.door {
        case .habit: return habit?.name ?? ""
        case .task: return task?.title ?? ""
        default: return coordinator.excerpt
        }
    }
    private var message: String {
        switch completion.door {
        case .habit: return String(localized: "「\(summary)」还没打卡")
        case .task: return summary
        default: return JourneyReminder.body(money: completion.door == .money)
        }
    }
    private var description: LocalizedStringKey {
        switch completion.door {
        case .thought: return "放进「想法」了。明天再写一句，\n看看那时的自己在想什么。"
        case .money: return "放进「财务」了。再记几笔，\n就能看出钱都花在哪儿了。"
        case .task: return "放进「任务」了。完成时，记得打个勾。"
        default: return "从今天开始，每一次坚持都会留在「习惯」里。"
        }
    }
    private var actionTitle: LocalizedStringKey {
        switch completion.door {
        case .thought: return "明天提醒我写一句"
        case .money: return "明天提醒我记账"
        case .task: return "设置待办提醒"
        default: return "选个打卡时间"
        }
    }
    var body: some View {
        JourneyColumn {
            if preview { reminder } else { receipt }
        }
        .onAppear {
            let clock = completion.habitReminder?.effectiveTime
            let hour = clock?.hour ?? (completion.door == .task ? 8 : 21)
            time = Calendar.current.date(bySettingHour: hour, minute: clock?.minute ?? 0, second: 0, of: Date()) ?? Date()
            if afterDue, let due = task?.dueDate { time = due }
            arrived = true
        }
        .disabled(busy)
    }
    private var receipt: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 20)
            JourneyDial(caption: String(localized: "记下了"), scale: 1.1)
                .overlay {
                    if !reduced {
                        Circle().fill(Color.holoPrimary).frame(width: 12, height: 12)
                            .offset(x: arrived ? 0 : -66, y: arrived ? 0 : 118)
                            .opacity(arrived ? 0 : 1).animation(.easeInOut(duration: 1.1), value: arrived)
                    }
                }.frame(minHeight: 264)
            Text(completion.door == .habit ? "今天，开始了。" : "记下了。").font(.journeyTitle)
            if !summary.isEmpty {
                Text(summary).font(.system(size: 19, design: .serif)).foregroundStyle(Color.holoToolAction)
                    .lineLimit(3).privacySensitive()
            }
            Text(description).lineSpacing(6).foregroundStyle(Color.holoToolTextSecondary)
            Spacer(minLength: 24)
            if canOffer {
                JourneyAction(label: actionTitle) {
                    if !exposed {
                        NotificationPermissionCoordinator.shared.recordOnboardingPrimerShown(source: completion.notificationSource)
                        exposed = true
                    }
                    preview = true
                }
                Button(coordinator.reopened ? "先不提醒，进入 Holo" : "先不提醒，选个首页") { skip() }.buttonStyle(HoloGhostLinkButtonStyle())
            } else {
                JourneyAction(label: coordinator.reopened ? "进入 Holo" : "选择首页外观") { coordinator.finishJourney() }
            }
        }.frame(maxWidth: .infinity).multilineTextAlignment(.center)
    }

    @ViewBuilder private var reminder: some View {
        Button { preview = false } label: {
            Image(systemName: "chevron.left").frame(width: 44, height: 44, alignment: .leading)
        }.accessibilityLabel("返回").disabled(failed)
        Text("通知预览").font(.footnote).foregroundStyle(Color.holoToolAction)
        Text(completion.door == .habit ? "想在几点打卡？" : hasTaskTime ? "到时间，提醒你。" : "明天几点提醒你？").font(.journeyTitle)
        notification.padding(.top, 12)
        if hasTaskTime {
            Text("沿用待办里设置的提醒，不会重复添加。").font(.subheadline)
        } else {
            DatePicker(completion.door == .habit ? "打卡日" : "明天，仅一次", selection: $time, displayedComponents: .hourAndMinute)
                .datePickerStyle(.compact).tint(Color.holoToolAction)
            HStack {
                ForEach(completion.door == .task ? [8,12,18] : [20,21,22], id: \.self) { hour in
                    let selected = Calendar.current.component(.hour, from: time) == hour && Calendar.current.component(.minute, from: time) == 0
                    Button {
                        time = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: time) ?? time
                    } label: {
                        Text(String(format: "%02d:00", hour)).frame(maxWidth: .infinity, minHeight: 44)
                            .background(selected ? Color.holoPrimary.opacity(0.15) : .holoToolInset, in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(HoloPressStyle()).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        if afterDue { Text("提醒时间不能晚于待办截止时间。").foregroundStyle(Color.holoToolError) }
        if completion.door == .habit {
            Text("按习惯的打卡日提醒，已打卡就不再提醒。可在习惯设置中更改。").font(.footnote)
        }
        Text("允许通知后，其他已启用的提醒和回顾也会生效。可在「设置 → 通知」中调整。")
            .font(.footnote).foregroundStyle(Color.holoToolTextSecondary)
        Spacer(minLength: 8)
        if failed {
            Text("记录已保存，提醒没有设置成功。").foregroundStyle(Color.holoToolError)
        }
        JourneyAction(label: busy ? "正在设置…" : failed ? "重试" : "开启提醒") {
            guard !busy else { return }
            busy = true
            Task { await confirm() }
        }.disabled(afterDue).opacity(afterDue ? 0.5 : 1).accessibilityIdentifier("onboarding.reminder.accept")
        Button("暂时不用") { skip() }.buttonStyle(HoloGhostLinkButtonStyle()).frame(maxWidth: .infinity)
    }

    private var notification: some View {
        VStack(spacing: 14) {
            if hasTaskTime {
                Text(task?.remindersArray.map(\.displayTitle).joined(separator: " · ") ?? "")
                    .font(.headline)
            } else {
                Text(time, style: .time).font(.system(size: 48, weight: .medium)).monospacedDigit()
            }
            HStack(spacing: 10) {
                if let image = UIImage(named: "AppIcon60x60") ?? UIImage(named: "AppIcon76x76") {
                    Image(uiImage: image).renderingMode(.original).resizable().frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack { Text(verbatim: "Holo").bold(); Spacer(); Text("现在").font(.caption) }
                    Text(message).lineLimit(3).privacySensitive()
                }.font(.system(size: 13))
            }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
        }.padding(16).background(
            LinearGradient(colors: [.holoPrimary.opacity(0.42), .holoPrimaryLight.opacity(0.6), .holoInfo.opacity(0.34)],
                           startPoint: .bottomLeading, endPoint: .topTrailing), in: RoundedRectangle(cornerRadius: 26))
    }

    private func skip() {
        if exposed && !failed { coordinator.chooseSkipReminderAndEnterHome() }
        else { coordinator.finishJourney() }
    }
    private func confirm() async {
        defer { busy = false }
        if !failed {
            let allowed = await NotificationPermissionCoordinator.shared.acceptOnboardingPrimer(source: completion.notificationSource)
            guard allowed else {
                coordinator.finishJourney()
                HoloToastCenter.shared.show(String(localized: "记录已保存，通知未开启。"), type: .info)
                return
            }
        }
        do {
            try await coordinator.scheduleJourney(completion, at: time)
            coordinator.measure(.scheduled)
            coordinator.finishJourney()
            HoloToastCenter.shared.show(String(localized: "提醒已设置"), type: .success)
        } catch {
            coordinator.measure(.failed)
            failed = true
        }
    }
}
#endif
