#if os(iOS)
import SwiftUI

struct JourneyInsights: View {
    @Binding var day: Int
    let coordinator: OnboardingDoorFlowCoordinator
    @State private var showRecords = false
    @State private var interacted = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let marks = [1,7,14,21,30]
    private var sample: JourneySample { JourneySample(day: day) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Holo AI　·　示例数据").font(.footnote).foregroundStyle(Color.holoToolAction)
            Text("有些变化，\n隔一段时间才看得见。").font(.journeyTitle)
            HStack {
                Text("第 \(day) 天").font(.subheadline.weight(.semibold))
                Spacer()
                Button("查看记录 ›") { coordinator.measure(.sources); showRecords = true }
                    .foregroundStyle(Color.holoToolAction).font(.footnote).frame(minHeight: 44)
            }
            matrix
            HStack {
                Text("每列一天，亮点代表有记录")
                Spacer()
                Text("\(sample.moduleCount) 个模块 · \(sample.recordCount) 条记录")
            }.font(.system(size: 11)).foregroundStyle(Color.holoToolTextSecondary)
            scrubber
            HoloHairlineDivider()
            let finding = sample.finding
            VStack(alignment: .leading, spacing: 5) {
                Text(finding.title).font(.system(size: 21, weight: .semibold, design: .serif))
                ForEach(finding.lines, id: \.self) { line in
                    Text(line).font(.system(size: 14)).lineSpacing(4)
                        .foregroundStyle(line.hasPrefix("「") ? Color.holoToolText : .holoToolTextSecondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
        }.sheet(isPresented: $showRecords) { records }
    }

    private var matrix: some View {
        let colors: [Color] = [.holoChart1, .holoPrimary, .holoToolSuccess, .holoChart8, .holoChart5]
        return HStack(spacing: 4) {
            VStack(spacing: 0) {
                ForEach(JourneySample.modules.indices, id: \.self) { i in
                    Text(JourneySample.modules[i]).font(.system(size: 12)).foregroundStyle(colors[i]).frame(height: 21)
                }
            }
            Canvas { context, size in
                let pitch = size.width / 30
                for row in colors.indices {
                    for column in 0..<30 {
                        let active = column < day && JourneySample.entries[column][row] != nil
                        let size = min(7, pitch * 0.69)
                        let rect = CGRect(x: pitch * (CGFloat(column)+0.5) - size/2, y: CGFloat(row)*21 + 10.5 - size/2, width: size, height: size)
                        context.fill(Path(ellipseIn: rect), with: .color(active ? colors[row] : Color.holoToolBorder))
                        if column == day-1 {
                            context.stroke(Path(ellipseIn: rect.insetBy(dx: -1, dy: -1)), with: .color(colors[row]), lineWidth: 0.8)
                        }
                    }
                }
            }.frame(height: 105)
        }.accessibilityHidden(true)
    }

    private var scrubber: some View {
        VStack(spacing: 0) {
            Text(day == 1 ? "向右拖动，看看一个月后的发现 →" : day == 30 ? "← 往回拖，看看发现是怎么来的" : "← 左右拖动，查看每天的变化 →")
                .font(.footnote.weight(.medium)).foregroundStyle(Color.holoToolAction)
            GeometryReader { geo in
                let width = max(1,geo.size.width - 44)
                let x = width * CGFloat(day-1)/29
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.holoToolBorder).frame(height: 6)
                    Capsule().fill(Color.holoPrimary).frame(width: x, height: 6)
                }.frame(width: width, height: 44).offset(x: 22)
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                    Image(systemName: "chevron.right")
                }
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(Color.white)
                    .frame(width: 40, height: 34).background(Color.holoPrimary, in: Capsule())
                    .overlay {
                        if day == 1 && !reduced && !interacted {
                            Capsule().stroke(Color.holoPrimary, lineWidth: 2)
                                .phaseAnimator([false, true]) { ring, expanded in
                                    ring.scaleEffect(expanded ? 1.28 : 1)
                                        .opacity(expanded ? 0.08 : 0.68)
                                } animation: { _ in .easeInOut(duration: 0.95) }
                        }
                    }.position(x: x+22, y: 22)
                // The hit area and the drawn thumb share the same 22 pt end insets.
                Color.clear.frame(height: 44).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        interacted = true
                        let fraction = min(1, max(0, (drag.location.x - 22) / width))
                        day = 1 + Int((fraction * 29).rounded())
                    })
                ForEach(marks, id: \.self) { mark in
                    Button("第\(mark)天") { interacted = true; day = mark }
                        .font(.system(size: 12)).foregroundStyle(day == mark ? Color.holoToolAction : .holoToolTextSecondary)
                        .frame(width: 44, height: 44)
                        .position(x: 22+width*CGFloat(mark-1)/29, y: 64)
                }
            }.frame(height: 86)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("记录天数").accessibilityValue("第 \(day) 天")
                .accessibilityIdentifier("onboarding.timeline")
                .accessibilityAdjustableAction { direction in
                    day = min(30,max(1,day + (direction == .increment ? 1 : -1)))
                }
        }
          .onChange(of: day) { _, value in
              interacted = true
              if marks.contains(value) { HapticManager.light() }
              coordinator.measure(.timeline)
              if value == 30 { coordinator.measure(.month) }
          }
    }

    private var records: some View {
        NavigationStack {
            List {
                Text("示例数据 · 只比较有步数记录的步行日与打车日。任务按计划日期统计。").font(.footnote)
                    .listRowBackground(Color.holoToolSurface)
                ForEach(Array(sample.records.indices.reversed()), id: \.self) { index in
                    Section("第 \(index+1) 天") {
                        ForEach(JourneySample.modules.indices, id: \.self) { i in
                            if let line = JourneySample.entries[index][i] {
                                LabeledContent(JourneySample.modules[i], value: line)
                                    .listRowBackground(Color.holoToolSurface)
                            }
                        }
                    }
                }
            }.holoFormSurface().navigationTitle("这些发现来自哪里？").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showRecords = false } }
        }
    }
}
#endif
