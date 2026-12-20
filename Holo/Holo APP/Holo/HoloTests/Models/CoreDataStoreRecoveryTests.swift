//
//  CoreDataStoreRecoveryTests.swift
//  HoloTests
//
//  存储装载指纹防护回归（2026-10-26 共享库迁移乒乓事故后收口）：
//  打开前只读指纹预检（一致放行/不一致拒绝/读不出拒绝/新路径放行）、
//  指纹不一致时拒绝打开且原库原地保留（绝不自动迁移、绝不备份重建空库）。
//  用临时目录 + 独立小模型驱动，不触碰共享 AppGroup 库。
//

import XCTest
import CoreData
import os.log
import SQLite3
@testable import Holo

final class CoreDataStoreRecoveryTests: XCTestCase {

    private var workDir: URL!
    private let logger = Logger(subsystem: "com.holo.app.tests", category: "StoreRecoveryTests")

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - 指纹冲突识别

    func test_habitFolderUpgradePreservesExistingStoreAndRecords() throws {
        let storeURL = workDir.appendingPathComponent("HabitBeforeFolders.sqlite")
        let batch = try XCTUnwrap(CoreDataStoreUpgrade.propertyHistory.firstIndex {
            $0.release == "习惯累计与文件夹"
        })
        let habitID = UUID()
        let recordID = UUID()
        try autoreleasepool {
            let model = CoreDataStack.shared.legacyDataModel(removing: CoreDataStoreUpgrade.additions(since: batch))
            model.entities = model.entities.filter { $0.name != "HabitFolder" }
            let oldStore = makeSyncContainer(model: model, storeURL: storeURL)
            XCTAssertNil(loadAndWait(oldStore))
            let context = oldStore.viewContext
            let habit = NSEntityDescription.insertNewObject(forEntityName: "Habit", into: context)
            habit.setValue(habitID, forKey: "id")
            habit.setValue("俯卧撑", forKey: "name")
            let record = NSEntityDescription.insertNewObject(forEntityName: "HabitRecord", into: context)
            record.setValue(recordID, forKey: "id")
            record.setValue(habitID, forKey: "habitId")
            record.setValue(NSNumber(value: 40), forKey: "value")
            record.setValue(habit, forKey: "habit")
            try context.save()
            let store = try XCTUnwrap(oldStore.persistentStoreCoordinator.persistentStores.first)
            try oldStore.persistentStoreCoordinator.remove(store)
        }

        let upgraded = makeSyncContainer(model: CoreDataStack.shared.createDataModel(), storeURL: storeURL)
        let description = try XCTUnwrap(upgraded.persistentStoreDescriptions.first)
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        if let error = loadAndWait(upgraded) { throw error }
        let habit = try XCTUnwrap(upgraded.viewContext.fetch(Habit.fetchRequest()).first)
        let record = try XCTUnwrap(upgraded.viewContext.fetch(HabitRecord.fetchRequest()).first)
        XCTAssertEqual(habit.id, habitID)
        XCTAssertNil(habit.folderID)
        XCTAssertEqual(record.id, recordID)
        XCTAssertEqual(record.valueDouble, 40)
        XCTAssertEqual(record.habit?.id, habitID)
        XCTAssertEqual(try upgraded.viewContext.count(for: NSFetchRequest<HabitFolder>(entityName: "HabitFolder")), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workDir.appendingPathComponent("StoreUpgradeBackups").path))
    }

    func test_isModelMismatch_matchesCocoaConflictFamily() {
        func cocoa(_ code: Int) -> Error {
            NSError(domain: NSCocoaErrorDomain, code: code)
        }
        XCTAssertTrue(CoreDataStack.isModelMismatch(cocoa(134100)), "134100 不兼容哈希属冲突族")
        XCTAssertTrue(CoreDataStack.isModelMismatch(cocoa(134130)), "134130 找不到源模型属冲突族")
        XCTAssertFalse(CoreDataStack.isModelMismatch(cocoa(134099)), "134099 不在冲突族")
        XCTAssertFalse(CoreDataStack.isModelMismatch(cocoa(134200)), "134200 不在冲突族")
        XCTAssertFalse(
            CoreDataStack.isModelMismatch(NSError(domain: "OtherDomain", code: 134100)),
            "其他 domain 不算冲突族"
        )
    }

    // MARK: - 冲突库备份

    func test_backupIncompatibleStoreFiles_movesTrioAndKeepsBackup() throws {
        let storeURL = workDir.appendingPathComponent("HoloDataModel.sqlite")
        try Data("main".utf8).write(to: storeURL)
        try Data("wal".utf8).write(to: workDir.appendingPathComponent("HoloDataModel.sqlite-wal"))
        try Data("shm".utf8).write(to: workDir.appendingPathComponent("HoloDataModel.sqlite-shm"))

        let moved = CoreDataStack.backupIncompatibleStoreFiles(at: storeURL, logger: logger)

        XCTAssertTrue(moved.hasMainFile, "主库文件应被挪走")
        XCTAssertTrue(moved.isComplete, "三件套应全部搬走成功：\(moved.failedFiles)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path), "原位不应再留主库文件")

        let leftovers = try FileManager.default.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil)
        let backups = leftovers.filter { $0.lastPathComponent.contains(".conflict-backup-") }
        XCTAssertEqual(backups.count, 3, "三件套各留一份备份，实际 \(backups.map(\.lastPathComponent))")
        XCTAssertTrue(backups.contains { $0.lastPathComponent.hasPrefix("HoloDataModel.sqlite.conflict-backup-") })
    }

    func test_backupIncompatibleStoreFiles_returnsFalseWhenNothingToMove() throws {
        let storeURL = workDir.appendingPathComponent("HoloDataModel.sqlite")
        let moved = CoreDataStack.backupIncompatibleStoreFiles(at: storeURL, logger: logger)
        XCTAssertFalse(moved.hasMainFile, "目录里没有库文件时不应报告已备份")
    }

    // MARK: - 打开前只读指纹预检（2026-10-26 共享库迁移乒乓事故收口）

    func test_storeFingerprintRejection_allowsFreshStorePath() {
        // 库文件不存在 = 全新安装，无指纹可核，必须放行
        let missingURL = workDir.appendingPathComponent("not-created.sqlite")
        let rejection = CoreDataStack.storeFingerprintRejection(at: missingURL, model: makeNoteModel(titleType: .stringAttributeType))
        XCTAssertNil(rejection, "不存在的库路径应放行（全新安装）")
    }

    func test_storeFingerprintRejection_allowsMatchingModel() throws {
        let storeURL = workDir.appendingPathComponent("HoloDataModel.sqlite")
        let modelA = makeNoteModel(titleType: .stringAttributeType)
        let containerA = makeSyncContainer(model: modelA, storeURL: storeURL)
        XCTAssertNil(loadAndWait(containerA), "建库应成功")
        if let storeA = containerA.persistentStoreCoordinator.persistentStores.first {
            try containerA.persistentStoreCoordinator.remove(storeA)
        }
        let rejection = CoreDataStack.storeFingerprintRejection(at: storeURL, model: modelA)
        XCTAssertNil(rejection, "同指纹模型应放行")
    }

    func test_storeFingerprintRejection_rejectsMismatchedModel() throws {
        let storeURL = workDir.appendingPathComponent("HoloDataModel.sqlite")
        let modelA = makeNoteModel(titleType: .stringAttributeType)
        let containerA = makeSyncContainer(model: modelA, storeURL: storeURL)
        XCTAssertNil(loadAndWait(containerA), "建库应成功")
        if let storeA = containerA.persistentStoreCoordinator.persistentStores.first {
            try containerA.persistentStoreCoordinator.remove(storeA)
        }
        // 同名实体同字段改类型：指纹不一致（轻量迁移推不动的形态）
        let modelB = makeNoteModel(titleType: .integer64AttributeType)
        let rejection = CoreDataStack.storeFingerprintRejection(at: storeURL, model: modelB)
        let fingerprintRejection = try XCTUnwrap(
            rejection as? CoreDataStack.StoreFingerprintRejection,
            "应拒绝并给出指纹预检错误，实际 \(String(describing: rejection))"
        )
        if case .mismatch(let onlyInStore, let onlyInModel, let hashDifferences) = fingerprintRejection.reason {
            XCTAssertEqual(hashDifferences, ["Note"], "哈希差异应点名 Note")
            XCTAssertTrue(onlyInStore.isEmpty && onlyInModel.isEmpty, "实体集合一致，仅哈希不同")
        } else {
            XCTFail("拒绝原因应为 mismatch，实际 \(fingerprintRejection.reason)")
        }
        XCTAssertTrue(CoreDataStack.isModelMismatch(fingerprintRejection), "预检拒绝应属指纹不一致族")
        // 原库必须原地保留——预检绝不移动/改写任何库文件
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path), "原库必须原地保留")
    }

    // MARK: - 建库半途被打断的空壳（2026-12-10 iOS 17/18 启动崩溃事故）

    /// 造一个「有效 SQLite 文件、占一页 4KB、零张表」的空壳，对齐事故现场
    /// （建库事务提交前进程崩溃、日志回滚后的残留形态）
    private func makeEmptyShell(at storeURL: URL) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(storeURL.path, &database), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(database, "CREATE TABLE Z_NOTE (Z_PK INTEGER PRIMARY KEY); DROP TABLE Z_NOTE;", nil, nil, nil),
            SQLITE_OK)
        sqlite3_close(database)
        let size = try FileManager.default.attributesOfItem(atPath: storeURL.path)[.size] as? NSNumber
        XCTAssertGreaterThanOrEqual(size?.intValue ?? 0, 4096, "空壳文件本身应存在")
        XCTAssertTrue(CoreDataStack.isEmptyStoreShell(at: storeURL))
    }

    func test_emptyStoreShell_isTreatedAsNewStoreAndLoads() throws {
        let storeURL = workDir.appendingPathComponent("Shell.sqlite")
        try makeEmptyShell(at: storeURL)
        XCTAssertTrue(CoreDataStack.isEmptyStoreShell(at: storeURL))
        let model = makeNoteModel(titleType: .stringAttributeType)
        XCTAssertNil(
            CoreDataStack.storeFingerprintRejection(at: storeURL, model: model),
            "零张表的空壳应按新库放行")

        // 放行后真能建起来、能写能读：用户从崩溃版升级过来不会停在保护页
        let container = makeSyncContainer(model: model, storeURL: storeURL)
        XCTAssertNil(loadAndWait(container), "在空壳上建库应成功")
        let context = container.viewContext
        let note = NSEntityDescription.insertNewObject(forEntityName: "Note", into: context)
        note.setValue("升级后第一条", forKey: "title")
        try context.save()
        let fetched = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Note"))
        XCTAssertEqual(fetched.count, 1)
        XCTAssertFalse(CoreDataStack.isEmptyStoreShell(at: storeURL), "建好后不再是空壳")
    }

    func test_storeWithTablesButNoMetadata_isStillRejected() throws {
        // 有表却读不出指纹 = 不是空壳，仍按未知差异拒绝（保护闸原口径不变）
        let storeURL = workDir.appendingPathComponent("HasTable.sqlite")
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(storeURL.path, &database), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, "CREATE TABLE Z_NOTE (Z_PK INTEGER PRIMARY KEY)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)
        XCTAssertFalse(CoreDataStack.isEmptyStoreShell(at: storeURL))
        XCTAssertTrue(
            CoreDataStack.storeFingerprintRejection(at: storeURL, model: makeNoteModel(titleType: .stringAttributeType))
                is CoreDataStack.StoreFingerprintRejection,
            "带表但无指纹的库必须继续拒绝")
    }

    func test_storeFingerprintRejection_rejectsUnreadableMetadata() throws {
        // 存在但非 Core Data 库的文件：读不出指纹 = 无法核验，按拒绝处理（宁可不工作）
        let storeURL = workDir.appendingPathComponent("garbage.sqlite")
        try Data("not a sqlite store".utf8).write(to: storeURL)
        let rejection = CoreDataStack.storeFingerprintRejection(at: storeURL, model: makeNoteModel(titleType: .stringAttributeType))
        XCTAssertTrue(
            rejection is CoreDataStack.StoreFingerprintRejection,
            "读不出指纹的库文件应被拒绝，实际 \(String(describing: rejection))"
        )
    }

    // MARK: - 端到端：指纹不一致 → 拒绝打开，绝不自动迁移/重建

    func test_loadStoreAllowingRecovery_refusesIncompatibleModel() throws {
        let storeURL = workDir.appendingPathComponent("HoloDataModel.sqlite")

        // 第一代模型：Note.title 为 String；建库并落一条数据
        let modelA = makeNoteModel(titleType: .stringAttributeType)
        let containerA = makeSyncContainer(model: modelA, storeURL: storeURL)
        let firstError = loadAndWait(containerA)
        XCTAssertNil(firstError, "首代模型应能直接建库")

        let contextA = containerA.viewContext
        let noteA = NSEntityDescription.insertNewObject(forEntityName: "Note", into: contextA)
        noteA.setValue("旧数据", forKey: "title")
        try contextA.save()

        // 释放第一代容器对库文件的占用，模拟「另一个进程先写完退出」
        if let storeA = containerA.persistentStoreCoordinator.persistentStores.first {
            try containerA.persistentStoreCoordinator.remove(storeA)
        }

        // 第二代模型：同名实体同名字段改成 Int64（轻量迁移推不动 → 指纹冲突）
        let modelB = makeNoteModel(titleType: .integer64AttributeType)
        let containerB = makeSyncContainer(model: modelB, storeURL: storeURL)

        // 2026-10-26 事故后语义：装载前指纹预检直接拒绝——
        // 绝不在指纹不一致的库上自动迁移，也不备份重建空库
        var refusalError: Error?
        let refusalDone = expectation(description: "refused load")
        CoreDataStack.loadStoreAllowingRecovery(containerB, logger: logger) { error in
            refusalError = error
            refusalDone.fulfill()
        }
        wait(for: [refusalDone], timeout: 10)
        let rejection = try XCTUnwrap(refusalError, "指纹不一致必须拒绝打开")
        XCTAssertTrue(CoreDataStack.isModelMismatch(rejection), "应为指纹不一致族错误，实际 \(rejection)")
        XCTAssertTrue(
            rejection is CoreDataStack.StoreFingerprintRejection,
            "应给出指纹预检错误供上层如实展示，实际 \(rejection)"
        )

        // 原库三件套原地保留，没有 conflict-backup 备份产生（未走重建分支）
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path), "原库必须原地保留")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: workDir.path)
        XCTAssertFalse(siblings.contains { $0.contains("conflict-backup") }, "不应产生冲突备份：\(siblings)")
    }

    // MARK: - 拒绝态下的重拉链路原语（恢复通道：从 iCloud 重新拉取）

    /// 指纹拒绝态（store 从未装载成功）是「从 iCloud 重新拉取」的起点态：
    /// 重拉链路用到的原语必须在该态下能推进，而不是挂死/抛错。
    /// 对应 CoreDataStack.backupAndRebuildStoreForCloudRepull 的逐步前提：
    /// 1) 拉取前计数快照（performBackgroundTask 在无已装载 store 的容器上要能完成）；
    /// 2) unloadStores 对未装载容器（空持久店 + viewContext.reset）不抛错；
    /// 3) 三件套挪走后，同模型在同路径重新装载成功（重建空库，新库无指纹 → 放行）。
    func test_cloudRepullPrimitives_progressFromRejectedState() throws {
        let storeURL = workDir.appendingPathComponent("HoloDataModel.sqlite")

        // 第一代模型建库（模拟旧版本创建的库）
        let modelA = makeNoteModel(titleType: .stringAttributeType)
        let containerA = makeSyncContainer(model: modelA, storeURL: storeURL)
        XCTAssertNil(loadAndWait(containerA), "首代模型应能直接建库")
        if let storeA = containerA.persistentStoreCoordinator.persistentStores.first {
            try containerA.persistentStoreCoordinator.remove(storeA)
        }

        // 第二代模型装载同一库 → 指纹预检拒绝，store 从未加入协调器（拒绝态）
        let modelB = makeNoteModel(titleType: .integer64AttributeType)
        let containerB = makeSyncContainer(model: modelB, storeURL: storeURL)
        let refusalError = loadAndWait(containerB)
        XCTAssertTrue(
            refusalError is CoreDataStack.StoreFingerprintRejection,
            "应被指纹预检拒绝进入拒绝态，实际 \(String(describing: refusalError))"
        )
        XCTAssertTrue(containerB.persistentStoreCoordinator.persistentStores.isEmpty, "拒绝态不应有已装载 store")

        // 1) 计数快照原语：无已装载 store 的容器上 performBackgroundTask 必须能完成
        let countDone = expectation(description: "background count completes")
        containerB.performBackgroundTask { context in
            let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Note")
            let count = (try? context.count(for: request)) ?? -1
            XCTAssertEqual(count, 0, "无 store 的容器计数应为 0")
            countDone.fulfill()
        }
        wait(for: [countDone], timeout: 10)

        // 2) 卸载原语：viewContext.reset + 遍历空持久店（未装载容器上等同无操作，不抛错）
        containerB.viewContext.reset()
        for store in containerB.persistentStoreCoordinator.persistentStores {
            try containerB.persistentStoreCoordinator.remove(store)
        }

        // 3) 备份三件套（cloudrepull 后缀）→ 同模型同路径重建空库装载成功
        let backup = CoreDataStack.moveStoreFiles(
            at: storeURL,
            suffix: CoreDataStack.cloudRepullBackupSuffix,
            logger: logger)
        XCTAssertTrue(backup.isComplete, "拒绝态原库三件套应可完整备份：\(backup.failedFiles)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeURL.path), "原位不应再留库文件")

        let containerC = makeSyncContainer(model: modelB, storeURL: storeURL)
        XCTAssertNil(loadAndWait(containerC), "挪走旧库后同模型重建空库应装载成功")
        XCTAssertFalse(containerC.persistentStoreCoordinator.persistentStores.isEmpty, "重建后应有已装载 store")
    }

    // MARK: - 辅助

    /// 单实体 Note（title 字段类型参数化，制造同名字段不同指纹的冲突对）
    private func makeNoteModel(titleType: NSAttributeType) -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "Note"
        entity.managedObjectClassName = "NSManagedObject"

        let title = NSAttributeDescription()
        title.name = "title"
        title.attributeType = titleType
        title.isOptional = true
        entity.properties = [title]

        model.entities = [entity]
        return model
    }

    private func makeSyncContainer(model: NSManagedObjectModel, storeURL: URL) -> NSPersistentContainer {
        let container = NSPersistentContainer(name: "HoloDataModel", managedObjectModel: model)
        let description = NSPersistentStoreDescription(url: storeURL)
        description.shouldAddStoreAsynchronously = false
        description.type = NSSQLiteStoreType
        container.persistentStoreDescriptions = [description]
        return container
    }

    /// 同步装载并回收完成回调里的错误
    private func loadAndWait(_ container: NSPersistentContainer) -> Error? {
        var loadError: Error?
        let done = expectation(description: "load \(container.name)")
        CoreDataStack.loadStoreAllowingRecovery(container, logger: logger) { error in
            loadError = error
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return loadError
    }
}


// MARK: - 升级登记簿与模型绊线（2026-11-02 根治「跳版老用户被整库拒开」）

final class CoreDataSchemaHistoryTests: XCTestCase {

    /// 模型绊线：当前模型每个实体的版本指纹必须与快照一致。变红 = 有人改了数据结构：
    /// 给已有实体加可选属性/关系 → 在 CoreDataStoreUpgrade.propertyHistory 追加一批并更新快照；
    /// 只加新表 → 只更新快照；删改属性、改类型 → 破坏性变更，先报东林。
    func test_schemaTripwire_currentModelMatchesSnapshot() {
        let actual = CoreDataStack.shared.createDataModel().entityVersionHashesByName
            .mapValues { $0.base64EncodedString() }
        let expected = Self.currentEntityHashes
        let changed = actual.keys.filter { expected[$0] != nil && expected[$0] != actual[$0] }.sorted()
        let added = actual.keys.filter { expected[$0] == nil }.sorted()
        let removed = expected.keys.filter { actual[$0] == nil }.sorted()
        let changedDetail = changed.map { "\($0)=\(actual[$0] ?? "")" }
        let addedDetail = added.map { "\($0)=\(actual[$0] ?? "")" }
        XCTAssertTrue(changed.isEmpty && added.isEmpty && removed.isEmpty, """
            数据模型变了——改动实体 \(changedDetail)，新增实体 \(addedDetail)，消失实体 \(removed)。
            给已有实体加可选属性/关系：在 CoreDataStoreUpgrade.propertyHistory 登记新批次并更新本快照；
            只加新表：只更新快照；删改属性或改类型：破坏性变更，先报东林。
            """)
    }

    /// 登记簿必须能把当前模型倒推回真实旧库的样子（锚点取自本机模拟器历史库只读比对）
    func test_registeredShapes_matchRealHistoricalStores() {
        for anchor in Self.legacyAnchors {
            guard let index = CoreDataStoreUpgrade.propertyHistory.firstIndex(where: { $0.release == anchor.release }) else {
                XCTFail("登记簿缺少批次「\(anchor.release)」")
                continue
            }
            let shape = CoreDataStack.shared.legacyModelHashes(removing: CoreDataStoreUpgrade.additions(since: index))
            for (entity, hash) in anchor.hashes {
                XCTAssertEqual(shape[entity]?.base64EncodedString(), hash,
                               "\(anchor.note)：\(entity) 倒推形态与真实旧库不符")
            }
        }
    }

    /// 登记项卫生：名字必须真实存在；属性可选或带默认值、关系可选（轻量迁移与 CloudKit 的共同前提）
    func test_registeredProperties_existAndAreAdditiveSafe() {
        let model = CoreDataStack.shared.createDataModel()
        for batch in CoreDataStoreUpgrade.propertyHistory {
            XCTAssertFalse(batch.additions.isEmpty, "「\(batch.release)」是空批次")
            for (entityName, names) in batch.additions {
                guard let entity = model.entitiesByName[entityName] else {
                    XCTFail("「\(batch.release)」登记了不存在的实体 \(entityName)")
                    continue
                }
                for name in names {
                    guard let property = entity.propertiesByName[name] else {
                        XCTFail("「\(batch.release)」登记了不存在的属性 \(entityName).\(name)")
                        continue
                    }
                    if let attribute = property as? NSAttributeDescription {
                        XCTAssertTrue(attribute.isOptional || attribute.defaultValue != nil,
                                      "\(entityName).\(name) 既非可选也无默认值，不能当增量升级登记")
                    } else {
                        XCTAssertTrue(property.isOptional, "\(entityName).\(name) 关系必须可选")
                    }
                }
            }
        }
    }

    /// 判定口径：一致 / 纯加表 / 登记形态 / 拒绝（未登记改表、降级）
    func test_verdict_classifiesStoreShapes() {
        let a = Data([1]), b = Data([2]), c = Data([3]), legacyB = Data([9])
        let model: [String: Data] = ["A": a, "B": b, "C": c]
        let shape: (Int) -> [String: Data] = { _ in ["A": a, "B": legacyB, "C": c] }
        func verdict(_ store: [String: Data]) -> CoreDataStoreUpgrade.Verdict {
            CoreDataStoreUpgrade.verdict(store: store, model: model, legacyShape: shape)
        }
        XCTAssertEqual(verdict(model), .identical)
        XCTAssertEqual(verdict(["A": a, "B": b]), .additiveTables)
        XCTAssertEqual(verdict(["A": a, "B": legacyB]),
                       .registered(release: CoreDataStoreUpgrade.propertyHistory.last?.release ?? ""))
        XCTAssertEqual(verdict(["A": a, "B": Data([7])]), .rejected, "未登记的改表必须拒开")
        XCTAssertEqual(verdict(["A": a, "B": b, "C": c, "D": Data([4])]), .rejected, "库比模型多出实体 = 降级，必须拒开")
    }

    /// 2026-11-26：未在手工登记簿中但严格纯增量加可选字段时，SQLite 列级核验自动放行（绝不阻塞用户）
    func test_sqliteAdditiveColumnUpgrade_allowsUnregisteredOptionalColumn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holo-additive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("test.sqlite")

        let oldModel = makeMinimalModel(includeExtraColumn: false)
        let psc = NSPersistentStoreCoordinator(managedObjectModel: oldModel)
        try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL, options: nil)
        try psc.persistentStores.forEach { try psc.remove($0) }

        let newModel = makeMinimalModel(includeExtraColumn: true)
        let storeHashes = try XCTUnwrap(CoreDataStack.readStoreModelVersionHashes(at: storeURL))
        XCTAssertTrue(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeURL, storeHashes: storeHashes, model: newModel))
        XCTAssertEqual(CoreDataStack.upgradeVerdict(store: storeHashes, model: newModel, storeURL: storeURL), .additiveColumns)
        XCTAssertNil(CoreDataStack.storeFingerprintRejection(at: storeURL, model: newModel))
    }

    /// 2026-11-26：老库比新模型多出列（删字段或旧版降级打开新版库）必须严格拒开
    func test_sqliteAdditiveColumnUpgrade_rejectsDroppedColumnOrDowngrade() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holo-downgrade-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("test.sqlite")

        // 先用新版建库（含 extraNote 列），再用旧版模型（不含 extraNote 列）尝试打开
        let newerModel = makeMinimalModel(includeExtraColumn: true)
        let psc = NSPersistentStoreCoordinator(managedObjectModel: newerModel)
        try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL, options: nil)
        try psc.persistentStores.forEach { try psc.remove($0) }

        let olderModel = makeMinimalModel(includeExtraColumn: false)
        let storeHashes = try XCTUnwrap(CoreDataStack.readStoreModelVersionHashes(at: storeURL))
        XCTAssertFalse(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeURL, storeHashes: storeHashes, model: olderModel))
        XCTAssertEqual(CoreDataStack.upgradeVerdict(store: storeHashes, model: olderModel, storeURL: storeURL), .rejected)
        XCTAssertNotNil(CoreDataStack.storeFingerprintRejection(at: storeURL, model: olderModel))
    }

    /// 2026-11-26：改列类型或新增非可选无默认值字段，SQLite 列级核验必须严格拒绝
    func test_sqliteAdditiveColumnUpgrade_rejectsTypeChangeAndNonOptionalAddition() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holo-unsafe-schema-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("test.sqlite")

        let baseModel = makeMinimalModel(includeExtraColumn: false)
        let psc = NSPersistentStoreCoordinator(managedObjectModel: baseModel)
        try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL, options: nil)
        try psc.persistentStores.forEach { try psc.remove($0) }
        let storeHashes = try XCTUnwrap(CoreDataStack.readStoreModelVersionHashes(at: storeURL))

        // 1) 改类型：title 从 String 改为 Int64
        let typeChangedModel = makeMinimalModel(includeExtraColumn: false)
        let titleAttr = try XCTUnwrap(typeChangedModel.entitiesByName["SampleItem"]?.attributesByName["title"])
        titleAttr.attributeType = .integer64AttributeType
        XCTAssertFalse(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeURL, storeHashes: storeHashes, model: typeChangedModel))
        XCTAssertEqual(CoreDataStack.upgradeVerdict(store: storeHashes, model: typeChangedModel, storeURL: storeURL), .rejected)

        // 2) 新增必填无默认值字段
        let nonOptionalModel = makeMinimalModel(includeExtraColumn: false)
        let entity = try XCTUnwrap(nonOptionalModel.entitiesByName["SampleItem"])
        let requiredAttr = NSAttributeDescription()
        requiredAttr.name = "mustHaveCode"
        requiredAttr.attributeType = .stringAttributeType
        requiredAttr.isOptional = false
        requiredAttr.defaultValue = nil
        entity.properties.append(requiredAttr)
        XCTAssertFalse(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeURL, storeHashes: storeHashes, model: nonOptionalModel))
        XCTAssertEqual(CoreDataStack.upgradeVerdict(store: storeHashes, model: nonOptionalModel, storeURL: storeURL), .rejected)
    }

    /// 2026-11-26 红队回归：同亲和类改类型（Date → Double）、收紧已有含 NULL 列为非可选、删除多对多关系，均必须严格拦截
    func test_sqliteAdditiveColumnUpgrade_rejectsDateToDoubleTightenedNullAndDroppedManyToMany() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holo-redteam-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A) Date → Double（两者 SQLite affinity 都是 REAL，必须靠 TIMESTAMP vs FLOAT 区分拦截）
        //    + 已有列含 NULL 时收紧为非可选无默认值，必须拦截
        let storeA = dir.appendingPathComponent("date-null.sqlite")
        let oldModelA = makeMinimalModel(includeExtraColumn: false)
        let oldItem = try XCTUnwrap(oldModelA.entitiesByName["SampleItem"])
        let createdAt = NSAttributeDescription()
        createdAt.name = "createdAt"
        createdAt.attributeType = .dateAttributeType
        createdAt.isOptional = true
        oldItem.properties.append(createdAt)
        do {
            let psc = NSPersistentStoreCoordinator(managedObjectModel: oldModelA)
            try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeA, options: nil)
            let ctx = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            ctx.persistentStoreCoordinator = psc
            let row = NSEntityDescription.insertNewObject(forEntityName: "SampleItem", into: ctx)
            row.setValue(UUID(), forKey: "id")
            // title 故意留 nil
            row.setValue(Date(), forKey: "createdAt")
            try ctx.save()
            try psc.persistentStores.forEach { try psc.remove($0) }
        }
        let hashesA = try XCTUnwrap(CoreDataStack.readStoreModelVersionHashes(at: storeA))

        let dateToDoubleModel = try XCTUnwrap(oldModelA.copy() as? NSManagedObjectModel)
        dateToDoubleModel.entitiesByName["SampleItem"]?.attributesByName["createdAt"]?.attributeType = .doubleAttributeType
        XCTAssertFalse(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeA, storeHashes: hashesA, model: dateToDoubleModel))

        let tightenedNullModel = try XCTUnwrap(oldModelA.copy() as? NSManagedObjectModel)
        tightenedNullModel.entitiesByName["SampleItem"]?.attributesByName["title"]?.isOptional = false
        XCTAssertFalse(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeA, storeHashes: hashesA, model: tightenedNullModel))

        // B) 删除多对多关系（旧库有 Z_<N>TAGS 联合表，新模型删除该关系 → 必须拦截）
        let storeB = dir.appendingPathComponent("many-to-many.sqlite")
        let m2mModel = makeManyToManyModel(includeRelationship: true)
        do {
            let psc = NSPersistentStoreCoordinator(managedObjectModel: m2mModel)
            try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeB, options: nil)
            try psc.persistentStores.forEach { try psc.remove($0) }
        }
        let hashesB = try XCTUnwrap(CoreDataStack.readStoreModelVersionHashes(at: storeB))
        let droppedM2MModel = makeManyToManyModel(includeRelationship: false)
        XCTAssertFalse(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeB, storeHashes: hashesB, model: droppedM2MModel))
    }

    private func makeManyToManyModel(includeRelationship: Bool) -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        let note = NSEntityDescription()
        note.name = "M2MNote"
        note.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let noteTitle = NSAttributeDescription()
        noteTitle.name = "title"
        noteTitle.attributeType = .stringAttributeType
        noteTitle.isOptional = true

        let tag = NSEntityDescription()
        tag.name = "M2MTag"
        tag.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let tagName = NSAttributeDescription()
        tagName.name = "name"
        tagName.attributeType = .stringAttributeType
        tagName.isOptional = true

        if includeRelationship {
            let tagsRel = NSRelationshipDescription()
            tagsRel.name = "tags"
            tagsRel.destinationEntity = tag
            tagsRel.isOptional = true
            tagsRel.maxCount = 0

            let notesRel = NSRelationshipDescription()
            notesRel.name = "notes"
            notesRel.destinationEntity = note
            notesRel.isOptional = true
            notesRel.maxCount = 0

            tagsRel.inverseRelationship = notesRel
            notesRel.inverseRelationship = tagsRel

            note.properties = [noteTitle, tagsRel]
            tag.properties = [tagName, notesRel]
        } else {
            note.properties = [noteTitle]
            tag.properties = [tagName]
        }
        model.entities = [note, tag]
        return model
    }

    /// 2026-11-26：干净关闭且目录只读（无法创建 -shm 锁文件）时，必须触发 immutable=1 兜底而不是误拒锁库
    func test_sqliteAdditiveColumnUpgrade_immutableFallbackOnReadOnlyDir() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holo-readonly-dir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let storeURL = dir.appendingPathComponent("test.sqlite")

        let oldModel = makeMinimalModel(includeExtraColumn: false)
        let psc = NSPersistentStoreCoordinator(managedObjectModel: oldModel)
        try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL, options: nil)
        try psc.persistentStores.forEach { try psc.remove($0) }
        // 清理 WAL/SHM 后将目录设为只读，强制普通 SQLITE_OPEN_READONLY 无法创建 -shm
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: storeURL.path + suffix)
            if FileManager.default.fileExists(atPath: sidecar.path) {
                try FileManager.default.removeItem(at: sidecar)
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)

        let newModel = makeMinimalModel(includeExtraColumn: true)
        let storeHashes = try XCTUnwrap(CoreDataStack.readStoreModelVersionHashes(at: storeURL))
        XCTAssertTrue(CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeURL, storeHashes: storeHashes, model: newModel))
        XCTAssertEqual(CoreDataStack.upgradeVerdict(store: storeHashes, model: newModel, storeURL: storeURL), .additiveColumns)
        XCTAssertNil(CoreDataStack.storeFingerprintRejection(at: storeURL, model: newModel))
    }

    /// 2026-11-26：用 Holo 真实完整模型（65 实体）模拟「漏登记新增可选字段」的端到端自动备份与无损升级
    func test_realFullModel_unregisteredAdditiveColumnUpgrade_succeedsEndToEnd() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holo-real-full-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("HoloReal.sqlite")
        let projectID = UUID()

        // 1) 用当前真实 65 实体模型建库并写入一条真实 SpendingProject
        try autoreleasepool {
            let currentModel = try XCTUnwrap(CoreDataStack.shared.createDataModel().copy() as? NSManagedObjectModel)
            for entity in currentModel.entities {
                entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
            }
            let psc = NSPersistentStoreCoordinator(managedObjectModel: currentModel)
            try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL, options: nil)
            let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            context.persistentStoreCoordinator = psc
            let project = NSEntityDescription.insertNewObject(forEntityName: "SpendingProject", into: context)
            project.setValue(projectID, forKey: "id")
            project.setValue("iCloud+", forKey: "name")
            project.setValue(Date(), forKey: "createdAt")
            try context.save()
            try psc.persistentStores.forEach { try psc.remove($0) }
        }

        // 2) 构造「未来版本真实完整模型」：给 SpendingProject 加一个未在 propertyHistory 登记的可选字段
        let futureModel = try XCTUnwrap(CoreDataStack.shared.createDataModel().copy() as? NSManagedObjectModel)
        for entity in futureModel.entities {
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        }
        let spendingProject = try XCTUnwrap(futureModel.entitiesByName["SpendingProject"])
        let futureNote = NSAttributeDescription()
        futureNote.name = "futureUnregisteredNote"
        futureNote.attributeType = .stringAttributeType
        futureNote.isOptional = true
        spendingProject.properties.append(futureNote)

        // 3) 校验 verdict 落到 .additiveColumns，并通过 loadStoreAllowingRecovery 完成先备份再无损迁移
        let storeHashes = try XCTUnwrap(CoreDataStack.readStoreModelVersionHashes(at: storeURL))
        XCTAssertEqual(CoreDataStack.upgradeVerdict(store: storeHashes, model: futureModel, storeURL: storeURL), .additiveColumns)

        let container = NSPersistentContainer(name: "HoloDataModel", managedObjectModel: futureModel)
        let description = NSPersistentStoreDescription(url: storeURL)
        description.shouldAddStoreAsynchronously = false
        description.type = NSSQLiteStoreType
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        container.persistentStoreDescriptions = [description]

        var loadError: Error?
        let done = expectation(description: "real full model additive upgrade")
        CoreDataStack.loadStoreAllowingRecovery(container, logger: Logger(subsystem: "com.holo.app.tests", category: "FullModelUpgrade")) { error in
            loadError = error
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertNil(loadError, "真实 65 实体模型未登记纯增量加字段应自动放行，实际报错：\(String(describing: loadError))")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("StoreUpgradeBackups").path), "升级前必须落一致性备份")

        let fetch = NSFetchRequest<NSManagedObject>(entityName: "SpendingProject")
        let rows = try container.viewContext.fetch(fetch)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.value(forKey: "id") as? UUID, projectID)
        XCTAssertEqual(rows.first?.value(forKey: "name") as? String, "iCloud+")
        rows.first?.setValue("无损升级验证", forKey: "futureUnregisteredNote")
        try container.viewContext.save()
    }

    private func makeMinimalModel(includeExtraColumn: Bool) -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "SampleItem"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)

        let idAttr = NSAttributeDescription()
        idAttr.name = "id"
        idAttr.attributeType = .UUIDAttributeType
        idAttr.isOptional = true

        let titleAttr = NSAttributeDescription()
        titleAttr.name = "title"
        titleAttr.attributeType = .stringAttributeType
        titleAttr.isOptional = true

        var props: [NSPropertyDescription] = [idAttr, titleAttr]
        if includeExtraColumn {
            let extraAttr = NSAttributeDescription()
            extraAttr.name = "extraNote"
            extraAttr.attributeType = .stringAttributeType
            extraAttr.isOptional = true
            props.append(extraAttr)
        }
        entity.properties = props
        model.entities = [entity]
        return model
    }

    // MARK: 当前模型快照（1.1.6，65 实体；Habit 含习惯描述，其余取自 1.1.4 构建写下的真实库）
    static let currentEntityHashes: [String: String] = [
        "Account": "2x54m/FMsSkocs81CnrvmpFy1rsAH0PrLI0lR7ds+ek=",
        "Anniversary": "CsOU1vM24WP4iciccGy3T9+iiqEqRk1dwgfd7Vy8Ecc=",
        "AnniversaryRing": "cg4a48Dcd5NmIqXek9rYRGfrRX/i1CCCDvD89W/5yfM=",
        "Budget": "hdkln9Baf0drjJZw054cMs0Gtigdoci+V3WZykA58Oc=",
        "Category": "ZYvOYKKZXU45rtHC2nOFDvl5Km6D8UYs41PAeB3lNr8=",
        "CategoryInductionRuleEntity": "zhmtSqr5/P2SVEMH1yYBioTo/eeOwzEdugrBHG0BqvA=",
        "CategoryMappingRecordEntity": "KYD1Whz7HpcK2GwRE8aZO1yZQGd00irIU6UIw4ncJX8=",
        "ChatMessage": "k8PzLmnOXfDd66YKDOymMmc6p5B4lYAvWYq18eXCkUw=",
        "CheckItem": "3nWdfd6a6vRzYdpnBVaPUNOiva5OaL8h/q7boT09ZBQ=",
        "FinanceProject": "sNx7xspijU0EKfDd3ivrxILuLyf+dFmCoVn9QkuJyGE=",
        "FocusSession": "tYD5rB8tiCmCPt5hZZ/TI9fzFAqlauE5cCI+SHEGgNQ=",
        "Goal": "OctYDLr2+/DaVCrMO1R9Wa/tkZfW7vjhEOQZUCwgMr8=",
        "GoalMetricLog": "xuieECsr9ezrYOW+O2udaRnXD0G0r9yhuT6xCwEThoY=",
        "GoalPlanRevisionMO": "rYag1nJkfPRtCQdkWPfbDtajnruma0TiuvBlFsQJjgA=",
        "GoalReviewLinkMO": "8JNdN7j7LY7HZwBNWrtHYPWz6XgTLcH3dPT89zu3nDg=",
        "GoalWorkshopSessionMO": "pYgJBbdBRy5RhlWZwEPEkaeYGo5++H8pcGe5LKcyS5I=",
        "Habit": "p7Vzrg5dLQtdg7qny3cattuGtOLNk33p/64gFxQzszE=",
        "HabitDailyConfirmationMO": "MP5sdx6f3gV3uMUjVjvozfxmwylPv6mF4ssI67GumwE=",
        "HabitFolder": "Pj5QC8VqlNmUcCD8yibTJXSS5wZdYgqJoR1hnLIgOms=",
        "HabitRecord": "HA+8OUQuXUOmCDv+lmEYppXSd/usihlFqMYScKp3ANM=",
        "HoloMatter": "QnFKzi5qiMscz4Qi2LiuWRs/UTzbyZhOoI7GJ4RXmow=",
        "HoloMatterEvent": "DI3IOkwbKaQYPl6oNkQleHclU1gsvMEFSJ0zuH96/bc=",
        "HoloMatterLink": "/X3ZPmwiE9QhHKMX6T7+yjUi7AegLZ0eJhDS0XC29gk=",
        "HoloMatterOpenLoop": "XF4ms8Fxk1TSSdfG7IjSD3jlWtrl+tCf6N3k2AycquA=",
        "HoloMemoryAnchorAliasMO": "qoFufCp4rSCHD8GAopE3sDijJtFpGA4CqGxEtwNcdFQ=",
        "HoloMemoryControlEventMO": "zBdzDxSjWFlPZZXok1ipteo1qZ9m3MhigGy2SvNOw6w=",
        "HoloMemoryControlStateMO": "bZWaFHAc+lOq2z5/uIMwQwiXtLsMFc3LjMjU+PNg8jI=",
        "HoloMemoryEvidenceMO": "OzecAjoNRp9K8bQlurIsAqv2aOBwc4KQzVN7yaD9BBU=",
        "HoloMemoryKnowledgeOperationMO": "Wfw1o2MsiThoZncBC+uOD6opzCtaDQlOLGcGHZtu8/A=",
        "HoloMemoryKnowledgeRevisionMO": "05M3jZ/1U0oOTL+DMw/wN8pKxvzuHLsPDUQjx1tQRws=",
        "HoloMemoryObservationRunMO": "WUXxXJX/ufdxky24ppDDVEkSVU+g1Kiisurqa9baf/8=",
        "HoloMemoryRecordMO": "YlLomzlAnsZJsjNN0pFu4ngUPkZTGHRfXXgd2Lez3Ns=",
        "HoloMemoryTombstoneMO": "pqZA2JGT1VkjqylWqtEgDe660DoDQphATLEHjTCep3w=",
        "HoloTaskExecutionReceipt": "DQYzF2N+IKUUMIIUbG2Hdh9/0HjsqwZ3rpilLpOGFAs=",
        "HoloTaskExecutionRevision": "x1iJTrRfVxyIcr9KA/pQ2RHm3JroBZcZKujbe/9iPLw=",
        "HoloTaskExecutionStep": "SaSb6JygZ8wN9sKlv0dbsA0lEHPvFb62MLYW958HYrs=",
        "HoloTodayPlanRevision": "lMeHgtRT+Eb3ec+huj+Yduc7dH4oONREGKn8mWTD9B8=",
        "HomeIconConfig": "uYB1deLFzNtPvLlosLz52UqqU53HeuNTKtbd2a0qNG0=",
        "ICloudSyncProbe": "XXI2mLg0VbUAgaIp03XfqdGfvj+RZ/vAvPmbyXT93tM=",
        "LifePlanMO": "bYmrq0xAO5onTspWvLoZ+qne55HrEB5KRz8HKrx6KVk=",
        "MemoryInsight": "z5QJtXYoNZ//92MwrPBqMf8j0OV/lU8bZ3s2u333tW8=",
        "MemoryInsightFeedback": "jwx7BsLoXJBSlhuHD2sYoyEzJvBCZg4P76JaY/rQAZI=",
        "PlanActionMO": "abGhiTUSHJtEZL3OyHe1VGLsTTiMiiB4S9lNwFvYGrY=",
        "PlanFeedbackMO": "gXZw+AppglM7pL6hrKa/Suj69iVlm2aYyczWpH5RfE8=",
        "PlanPriorityMO": "kG/YUx0HuYacI1dpT2hsFG7GyZu9xVFtGPjFbj+4ivk=",
        "PlanRunMO": "BsliMYM5xj7ESQ/1iLfYJ5/qt9s5/ZTw6Zcdx0doQXY=",
        "PlanSignalMO": "ip6+cnUuLPEpbKdIVV8sKHTYYLWxPT1bo1gjev78/SY=",
        "RecycleBinBatch": "QIouNCais6f37FpCYqQwjf84Cn1NanTA5a2ioFCm8EU=",
        "RepeatRule": "pC6XzT5J9+tkBesxqhgR9gZPb4RGTCytqXL7iLyJRqI=",
        "SpendingProject": "IQYckCJTp5J8dPL2W1My6Sz/EQDQSo+JD1asn3N/tB4=",
        "TaskAttachment": "1/3Y51dfSZQoa2dEwV/9c97xECRrBNJyqg0b+ZleC+c=",
        "TaskScheduleMirror": "sWvW52Dk23TP4qrYF+gJ/7TEtCiPwrhaJv9KeS/5S/A=",
        "Thought": "yr4JRLLgySoKq+56tWM8Puysr3knQvKi1FpE/LB35fc=",
        "ThoughtAttachment": "F+TefCdC0r/yV90oGe4hwBJebgDQ7YbMqvqMnJT84Mg=",
        "ThoughtReference": "BVuof89riyx6hBlsB/qotx9QmXXswC8XRheIIpwoDOM=",
        "ThoughtTag": "C6GQVqw35DJoSK0Xx1RCvXm/jqn1lkbhYss2fnOSivk=",
        "ThoughtTagAssignment": "Hie3z2Z39AsjSR/kCrGMgAs1g9TGb2xJ49SuU+lmW/g=",
        "ThoughtTagConvergenceRejection": "Kw11G2MlnzaVEpf1G7XWJn9IBRK/KoEJ8vtfPfMMBiM=",
        "ThoughtTopicLink": "+xB4k9FExttIP25MRdNz1qe7f8o6/5WIN0M5dbWivd0=",
        "TodoFolder": "Wl1goHqCx9oGScQ9uJDq70Zdmt9VqvGwlWyA/Bte4is=",
        "TodoList": "I8foRw/pGGAplOubmLHXfLrm82jqBaCtgMJ0etovkDw=",
        "TodoTag": "oImgH+BtB4dN4b2PYdrrBOETV+jkkclUzO5fQ0eB8tg=",
        "TodoTask": "rlAXWgoKqzEqXHGR00PJ/52g3Ru07Vt1mEnM79i1Zg0=",
        "Topic": "a1FFJfgpbTGE899p4X+nEcRf1wS4NzNauPrGGitIsG8=",
        "Transaction": "lY9YSCU4AwLtJc1GGPrJ302xVzxHbOmQnxX4aehSWzg=",
        "TransactionAttachment": "Co2y517EKCQINYHGpWgtLECXnnXlRbznoxBv70bTITQ=",
        // 1.2.4 购物小账明细一期：纯新增 2 张表，无既有实体改动（只更新快照）
        "TransactionLineItem": "nLsa6Pk75E2drwT1zT8oF6gZhiEpBlekS+1JR3ExmhQ=",
        "TransactionReceiptMeta": "yUMLCynvteMptWU6qdZdh3p/8cC1PEILV75jIdtmhqA=",
        "UserAvatarEntity": "RGNVTE+zZtYf/JzaxmJajBY2uPZUosC4XDgRpnKGkRQ=",
        "UserPreferenceEntity": "d2n0eWHrPSB5FoeLj71jqG8fF7dW6AiSeNin4WllQwY=",
        "VisualAsset": "daQBTzsv64K6znyE4VU/xGHyPg5PxW+I42yNTb7m9yw=",
        "VisualAssetTombstone": "rcyGNqZIJRGOsRRmk3X7R1W0lQygKH2hfqS80auzk2Y=",
        "VisualPlacementRevision": "rO5j1kxinIjsCHgr+WaH+AeVXRlwAiaGcVmLn3ci0Aw=",
    ]

    // MARK: 历史形态锚点（真实旧库中与当前不同的实体指纹）
    static let legacyAnchors: [(release: String, note: String, hashes: [String: String])] = [
        ("习惯文件夹外观", "文件夹增加 Emoji 前", [
            "HabitFolder": "Bb8UNHCdxVbjm/i2/RT9ZndU648D7GVsDNVEjLB8Els=",
        ]),
        ("1.1.8（信用卡还款提醒）", "11-09 模拟器库 · 还款提醒落地前形态", [
            "Account": "ovMHcXG4YxhTNgKPpW8eLMO0cUcZWllBCcle/nWSGkI=",
        ]),
        ("1.1.6（习惯描述）", "11-02 库 · 1.1.3/1.1.4 正式版形态", [
            "Habit": "3MlFS2KW4u3JuzCrbYywWg/yVWOEFWXTPjG7wQ6VmUM=",
        ]),
        ("1.1.3", "10-18 库 · 1.1.1/1.1.2 正式版形态", [
            "GoalPlanRevisionMO": "Ad638sYoGieQGV4k4OUB3oWPvCzJPZ3124nvzI8PV48=",
            "Habit": "QBk9RTR8QrKuNK3b34zJCHgCdEimdJ4KY/b7unhrdO0=",
            "Thought": "82srlx8J3kSfAxenFQraaRpxHVYRuohWDBdKszX/bMc=",
            "ThoughtTag": "S6L7n1ulLoxgEi2HlcZK59UBQe7IS3TqTZFtxZn8uao=",
        ]),
        ("1.1.1", "10-10 库 · 1.1.0 正式版形态", [
            "CheckItem": "3T5fF/XqTLBmiPJ++lDgudUuaiFu0mTSD90P8JpvUL8=",
            "GoalPlanRevisionMO": "Ad638sYoGieQGV4k4OUB3oWPvCzJPZ3124nvzI8PV48=",
            "Habit": "QBk9RTR8QrKuNK3b34zJCHgCdEimdJ4KY/b7unhrdO0=",
            "Thought": "82srlx8J3kSfAxenFQraaRpxHVYRuohWDBdKszX/bMc=",
            "ThoughtTag": "S6L7n1ulLoxgEi2HlcZK59UBQe7IS3TqTZFtxZn8uao=",
            "TodoList": "xcBu77B4NiHDhXhpEN9LrSQQPl7I1E99AP4G7aKViTQ=",
            "Topic": "2aGluMIF6Z3+SXcJPLZvR1lAUwTpBDyQ2psPISU4Y1M=",
        ]),
        ("1.1.0（任务分类）", "10-05 开发库", [
            "CheckItem": "3T5fF/XqTLBmiPJ++lDgudUuaiFu0mTSD90P8JpvUL8=",
            "GoalPlanRevisionMO": "Ad638sYoGieQGV4k4OUB3oWPvCzJPZ3124nvzI8PV48=",
            "Habit": "QBk9RTR8QrKuNK3b34zJCHgCdEimdJ4KY/b7unhrdO0=",
            "Thought": "82srlx8J3kSfAxenFQraaRpxHVYRuohWDBdKszX/bMc=",
            "ThoughtTag": "S6L7n1ulLoxgEi2HlcZK59UBQe7IS3TqTZFtxZn8uao=",
            "TodoList": "xcBu77B4NiHDhXhpEN9LrSQQPl7I1E99AP4G7aKViTQ=",
            "TodoTask": "Cc/H1iJ8DmEIVvfPrBVh/54H3SaIYunLnijjRVxGOxw=",
            "Topic": "2aGluMIF6Z3+SXcJPLZvR1lAUwTpBDyQ2psPISU4Y1M=",
        ]),
        ("1.0.9（习惯暂停、退款与账单附件）", "10-01 开发库", [
            "ChatMessage": "Xf+Fmymwt2SRkgZoYJPEt70XrGc3W/LziX7ZW/zrwaU=",
            "CheckItem": "3T5fF/XqTLBmiPJ++lDgudUuaiFu0mTSD90P8JpvUL8=",
            "GoalPlanRevisionMO": "Ad638sYoGieQGV4k4OUB3oWPvCzJPZ3124nvzI8PV48=",
            "Habit": "w4uv4jOlzoQgczDqDnV6Pt4hMaWJCFypnmlUgrCOQyM=",
            "Thought": "82srlx8J3kSfAxenFQraaRpxHVYRuohWDBdKszX/bMc=",
            "ThoughtTag": "S6L7n1ulLoxgEi2HlcZK59UBQe7IS3TqTZFtxZn8uao=",
            "TodoList": "xcBu77B4NiHDhXhpEN9LrSQQPl7I1E99AP4G7aKViTQ=",
            "TodoTask": "Cc/H1iJ8DmEIVvfPrBVh/54H3SaIYunLnijjRVxGOxw=",
            "Topic": "2aGluMIF6Z3+SXcJPLZvR1lAUwTpBDyQ2psPISU4Y1M=",
            "Transaction": "jE/8JcBF/w9lo7NzXxDjLqf0UD9ZN0dvr8sw7gMmE/M=",
        ]),
        ("1.0.8", "09-18 库 · 1.0.7 形态", [
            "ChatMessage": "Xf+Fmymwt2SRkgZoYJPEt70XrGc3W/LziX7ZW/zrwaU=",
            "CheckItem": "3T5fF/XqTLBmiPJ++lDgudUuaiFu0mTSD90P8JpvUL8=",
            "GoalPlanRevisionMO": "Ad638sYoGieQGV4k4OUB3oWPvCzJPZ3124nvzI8PV48=",
            "Habit": "w4uv4jOlzoQgczDqDnV6Pt4hMaWJCFypnmlUgrCOQyM=",
            "HoloMatterLink": "xqKV42t3mtPWL4kPFxlupZllTzFGEAeTbGMTG47771M=",
            "Thought": "82srlx8J3kSfAxenFQraaRpxHVYRuohWDBdKszX/bMc=",
            "ThoughtTag": "S6L7n1ulLoxgEi2HlcZK59UBQe7IS3TqTZFtxZn8uao=",
            "TodoList": "xcBu77B4NiHDhXhpEN9LrSQQPl7I1E99AP4G7aKViTQ=",
            "TodoTask": "nmmlRBZFSl+KCbYr3pQ3YdwaMOjyg98aqd+VjZvo02A=",
            "Topic": "2aGluMIF6Z3+SXcJPLZvR1lAUwTpBDyQ2psPISU4Y1M=",
            "Transaction": "jE/8JcBF/w9lo7NzXxDjLqf0UD9ZN0dvr8sw7gMmE/M=",
        ]),
        ("1.0.7（目标共创）", "09-16 库 · 1.0.6 形态", [
            "ChatMessage": "Xf+Fmymwt2SRkgZoYJPEt70XrGc3W/LziX7ZW/zrwaU=",
            "CheckItem": "3T5fF/XqTLBmiPJ++lDgudUuaiFu0mTSD90P8JpvUL8=",
            "Goal": "e8qWjA3mbuabSVmt+puhOKHtfNtyL6rzwik0m3LhTkE=",
            "Habit": "w4uv4jOlzoQgczDqDnV6Pt4hMaWJCFypnmlUgrCOQyM=",
            "HoloMatterLink": "xqKV42t3mtPWL4kPFxlupZllTzFGEAeTbGMTG47771M=",
            "Thought": "82srlx8J3kSfAxenFQraaRpxHVYRuohWDBdKszX/bMc=",
            "ThoughtTag": "S6L7n1ulLoxgEi2HlcZK59UBQe7IS3TqTZFtxZn8uao=",
            "TodoList": "xcBu77B4NiHDhXhpEN9LrSQQPl7I1E99AP4G7aKViTQ=",
            "TodoTask": "nmmlRBZFSl+KCbYr3pQ3YdwaMOjyg98aqd+VjZvo02A=",
            "Topic": "2aGluMIF6Z3+SXcJPLZvR1lAUwTpBDyQ2psPISU4Y1M=",
            "Transaction": "jE/8JcBF/w9lo7NzXxDjLqf0UD9ZN0dvr8sw7gMmE/M=",
        ]),
    ]
}
