//
//  AnniversaryRingTests.swift
//  HoloTests
//
//  纪念日「年轮」：圈序计算、分量档位、写入幂等、多端重复取最新。
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class AnniversaryRingTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var store: AnniversaryRingStore!
    private let calendar = Calendar.current

    override func setUp() {
        super.setUp()
        let container = NSPersistentContainer(
            name: "AnniversaryRingTest",
            managedObjectModel: CoreDataStack.shared.persistentContainer.managedObjectModel
        )
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error { XCTFail("测试上下文加载失败：\(error)") }
        }
        context = container.viewContext
        store = AnniversaryRingStore(context: context)
    }

    override func tearDown() {
        store = nil
        context = nil
        super.tearDown()
    }

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private func makeYearly(start: Date) -> Anniversary {
        Anniversary.create(in: context, title: "在一起", date: start, type: .anniversary, repeatYearly: true)
    }

    // MARK: - 圈序

    func test_cycleIndex_onTheDay_isYearsElapsed() {
        let a = makeYearly(start: date(2023, 12, 2))
        XCTAssertEqual(a.currentCycleIndex(reference: date(2026, 12, 2)), 3)
    }

    func test_cycleIndex_beforeNextOccurrence_staysOnLastPassed() {
        let a = makeYearly(start: date(2023, 12, 2))
        // 2026-12-02 刚过完第 3 圈，之后到下个周年前都还停在第 3 圈（允许补写）
        XCTAssertEqual(a.currentCycleIndex(reference: date(2027, 6, 1)), 3)
        // 2026-11-20 离第 3 圈还有十来天，停在第 2 圈
        XCTAssertEqual(a.currentCycleIndex(reference: date(2026, 11, 20)), 2)
    }

    func test_cycleIndex_firstYearNotYetReached_isNil() {
        let a = makeYearly(start: date(2026, 3, 1))
        XCTAssertNil(a.currentCycleIndex(reference: date(2026, 12, 2)), "第一个周年之前只有起点，没有可写的周年圈")
    }

    func test_cycleIndex_nonRepeating_isNil() {
        let a = Anniversary.create(in: context, title: "倒数", date: date(2023, 1, 1), type: .countdown, repeatYearly: false)
        XCTAssertNil(a.currentCycleIndex(reference: date(2026, 12, 2)))
    }

    // MARK: - 分量档位

    func test_tier_firstAndEveryFifthYearAreMajor() {
        XCTAssertEqual(AnniversaryCeremonyTier.tier(forCycle: 1), .major)
        XCTAssertEqual(AnniversaryCeremonyTier.tier(forCycle: 2), .standard)
        XCTAssertEqual(AnniversaryCeremonyTier.tier(forCycle: 3), .standard)
        XCTAssertEqual(AnniversaryCeremonyTier.tier(forCycle: 5), .major)
        XCTAssertEqual(AnniversaryCeremonyTier.tier(forCycle: 10), .major)
        XCTAssertEqual(AnniversaryCeremonyTier.tier(forCycle: 11), .standard)
    }

    // MARK: - 写入

    func test_upsert_sameCycleTwice_keepsOneRowAndUpdatesText() throws {
        let a = makeYearly(start: date(2023, 12, 2))
        try store.upsertRing(anniversaryId: a.id, cycleIndex: 3, text: "第一版", photoData: nil)
        try store.upsertRing(anniversaryId: a.id, cycleIndex: 3, text: "改过的话", photoData: nil)
        let rings = store.rings(for: a.id)
        XCTAssertEqual(rings.count, 1)
        XCTAssertEqual(rings.first?.text, "改过的话")
    }

    func test_rings_sortedAscendingByCycle_andScopedToAnniversary() throws {
        let a = makeYearly(start: date(2023, 12, 2))
        let b = makeYearly(start: date(2020, 1, 1))
        try store.upsertRing(anniversaryId: a.id, cycleIndex: 2, text: "二", photoData: nil)
        try store.upsertRing(anniversaryId: a.id, cycleIndex: 1, text: "一", photoData: nil)
        try store.upsertRing(anniversaryId: b.id, cycleIndex: 1, text: "别人的", photoData: nil)
        XCTAssertEqual(store.rings(for: a.id).map(\.cycleIndex), [1, 2])
        XCTAssertEqual(store.rings(for: b.id).count, 1)
    }

    func test_rings_duplicateFromOtherDevice_returnsLatestUpdated() throws {
        let a = makeYearly(start: date(2023, 12, 2))
        // 模拟两台设备各自创建了同一圈（绕过 upsert 直接插入）
        let older = AnniversaryRing(context: context)
        older.id = UUID(); older.anniversaryId = a.id; older.cycleIndex = 3
        older.text = "旧"; older.createdAt = date(2026, 12, 2); older.updatedAt = date(2026, 12, 2)
        let newer = AnniversaryRing(context: context)
        newer.id = UUID(); newer.anniversaryId = a.id; newer.cycleIndex = 3
        newer.text = "新"; newer.createdAt = date(2026, 12, 3); newer.updatedAt = date(2026, 12, 3)
        try context.save()
        let rings = store.rings(for: a.id)
        XCTAssertEqual(rings.count, 1)
        XCTAssertEqual(rings.first?.text, "新")
    }

    func test_upsert_emptyTextAndNoPhoto_removesRing() throws {
        let a = makeYearly(start: date(2023, 12, 2))
        try store.upsertRing(anniversaryId: a.id, cycleIndex: 3, text: "有话", photoData: nil)
        try store.upsertRing(anniversaryId: a.id, cycleIndex: 3, text: "  ", photoData: nil)
        XCTAssertTrue(store.rings(for: a.id).isEmpty, "清空文字且无照片等于撤回这一圈，不留空圈")
    }

    func test_previousRings_returnsLatestTwoBeforeCycle() throws {
        let a = makeYearly(start: date(2023, 12, 2))
        for i in 1...3 { try store.upsertRing(anniversaryId: a.id, cycleIndex: Int16(i), text: "第\(i)圈", photoData: nil) }
        let prev = store.previousRings(for: a.id, before: 3, limit: 2)
        XCTAssertEqual(prev.map(\.cycleIndex), [2, 1], "去年在前、前年在后")
    }

    // MARK: - 当天开场只放一次

    func test_openingLedger_playsOncePerDay() {
        let defaults = UserDefaults(suiteName: "AnniversaryRingTests-\(UUID().uuidString)")!
        let id = UUID()
        let day = date(2026, 12, 2)
        XCTAssertFalse(AnniversaryOpeningLedger.hasPlayed(id, on: day, defaults: defaults))
        AnniversaryOpeningLedger.markPlayed(id, on: day, defaults: defaults)
        XCTAssertTrue(AnniversaryOpeningLedger.hasPlayed(id, on: day, defaults: defaults))
        XCTAssertFalse(AnniversaryOpeningLedger.hasPlayed(id, on: date(2027, 12, 2), defaults: defaults), "次年同一天要重新开场")
        XCTAssertFalse(AnniversaryOpeningLedger.hasPlayed(UUID(), on: day, defaults: defaults), "别的纪念日不受影响")
    }
}
