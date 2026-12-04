#if DEBUG && targetEnvironment(simulator)
import CoreData
import Foundation

/// 纪念日「年轮」走查数据（2026-12-02）。仅模拟器 DEBUG + 启动参数 UITEST_SEED_ANNIVERSARY_RINGS 时写入虚构数据：
/// - 「验收·在一起」：起点恰为三年前的今天（当天开幕态），已写第 1、2 圈
/// - 「验收·妈妈生日」：40 天后的生日（平时态，无年轮）
/// 附加参数 UITEST_OPEN_ANNIVERSARY 会在写入后直接深链进「在一起」详情。幂等：按名称判重。
@MainActor
enum AnniversaryRingUITestSeeder {

    static func seedIfNeeded(context: NSManagedObjectContext, now: Date = Date()) {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("UITEST_SEED_ANNIVERSARY_RINGS") else { return }
        let calendar = Calendar.current

        let together = existing(named: "验收·在一起", in: context) ?? {
            let start = calendar.date(byAdding: .year, value: -3, to: calendar.startOfDay(for: now)) ?? now
            let item = Anniversary.create(in: context, title: "验收·在一起", date: start, type: .anniversary,
                                          note: "今天在海边说好要一直走下去", repeatYearly: true)
            seedRing(context, item.id, 1, "第一次一起过冬天，围巾是你织歪的那条。")
            seedRing(context, item.id, 2, "下雨也去了那家面馆，你说明年还来。")
            return item
        }()

        if existing(named: "验收·妈妈生日", in: context) == nil {
            let birthday = calendar.date(byAdding: .day, value: 40, to: calendar.startOfDay(for: now)) ?? now
            let born = calendar.date(byAdding: .year, value: -58, to: birthday) ?? birthday
            _ = Anniversary.create(in: context, title: "验收·妈妈生日", date: born, type: .birthday, repeatYearly: true)
        }
        try? context.save()

        if arguments.contains("UITEST_OPEN_ANNIVERSARY") {
            let id = together.id
            Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                DeepLinkState.shared.navigate(to: .anniversaryDetail(anniversaryId: id))
            }
        }
    }

    private static func existing(named title: String, in context: NSManagedObjectContext) -> Anniversary? {
        let request = Anniversary.fetchRequest()
        request.predicate = NSPredicate(format: "title == %@", title)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    private static func seedRing(_ context: NSManagedObjectContext, _ id: UUID, _ cycle: Int16, _ text: String) {
        let ring = AnniversaryRing(context: context)
        ring.id = UUID()
        ring.anniversaryId = id
        ring.cycleIndex = cycle
        ring.text = text
        ring.createdAt = Date()
        ring.updatedAt = Date()
    }
}
#endif
