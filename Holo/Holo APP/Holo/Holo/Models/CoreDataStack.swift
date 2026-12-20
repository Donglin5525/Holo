//
//  CoreDataStack.swift
//  Holo
//
//  Core Data 数据栈管理器
//  负责管理 Core Data 的持久化容器、上下文和保存操作
//
//  使用 NSPersistentCloudKitContainer 将本地 Core Data store 镜像到用户的 iCloud 私有数据库。
//  业务层仍通过 Core Data Repository 读写本地 store；同步由系统在后台调度。

import CoreData
import CloudKit
import SQLite3
import os.log

/// Core Data 数据栈单例
/// 提供统一的 Core Data 访问入口，确保数据一致性
/// 线程安全：支持后台线程预加载，主线程安全访问
nonisolated class CoreDataStack: @unchecked Sendable {

    // MARK: - Singleton

    /// 共享实例
    static let shared = CoreDataStack()

    // MARK: - Thread-Safe Properties

    /// 线程安全锁，保护 _persistentContainer / _storeLoaded / continuations 的读写（只做瞬时状态存取，绝不在持锁期间调用 CoreData）
    private let lock = NSLock()

    /// 仅序列化容器构建过程。锁序固定 buildLock → lock 单向获取，杜绝倒致死锁
    private let buildLock = NSLock()

    /// 持久化容器（线程安全存储）
    nonisolated(unsafe) private var _persistentContainer: NSPersistentContainer?

    /// Store 是否已加载完毕
    nonisolated(unsafe) private var _storeLoaded = false

    /// 等待 store 加载完毕的 continuation 列表
    nonisolated(unsafe) private var _storeLoadContinuations: [CheckedContinuation<Void, Never>] = []

    /// R01（2026-10-04 体检）：加载终态。true = 成功或失败已定，后续等待方立即返回。
    /// 失败不再终止进程；失败原因存 _storeLoadError 供恢复门如实展示。
    nonisolated(unsafe) private var _storeLoadSettled = false
    nonisolated(unsafe) private var _storeLoadError: Error?
    nonisolated(unsafe) private var _containerBuildScheduled = false
    private static let storeWorkQueue = DispatchQueue(label: "com.holo.store-startup", qos: .userInitiated)

    /// 持久化容器（线程安全延迟初始化）
    /// 首次访问时创建容器并异步加载 store，不阻塞调用线程。
    /// 构建期间不得持有 lock：store 加载完成回调需要拿 lock 置位 _storeLoaded，
    /// 若构建线程持锁做 CoreData 工作（viewContext 配置会同步等装载队列），
    /// 两条队列互等即死锁（2026-09-17 全新安装首启三方锁实锤）。
    nonisolated var persistentContainer: NSPersistentContainer {
        lock.lock()
        if let container = _persistentContainer {
            lock.unlock()
            return container
        }
        lock.unlock()

        // 并发首建由 buildLock 定唯一胜者；后来者二次检查后复用胜者容器
        buildLock.lock()
        defer { buildLock.unlock() }

        lock.lock()
        if let container = _persistentContainer {
            lock.unlock()
            return container
        }
        lock.unlock()

        let container = buildContainer()
        lock.lock()
        _persistentContainer = container
        lock.unlock()
        return container
    }

    /// Core Data store 是否已加载完毕
    nonisolated var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _storeLoaded
    }
    
    /// 构建并异步加载持久化容器
    /// store 加载在后台进行，不阻塞调用线程
    /// 加载完成后通过 resume continuations 通知 await waitUntilReady() 的调用方
    nonisolated func buildContainer() -> NSPersistentContainer {
        let model = createDataModel()

        let cloudKitAvailable = CloudKitRuntimeAvailability.isAvailable
        let container: NSPersistentContainer = cloudKitAvailable
            ? NSPersistentCloudKitContainer(name: "HoloDataModel", managedObjectModel: model)
            : NSPersistentContainer(name: "HoloDataModel", managedObjectModel: model)

        if let description = container.persistentStoreDescriptions.first {
            description.url = Self.resolveStoreURLForMigration(model: model)

            // 异步加载：不阻塞调用线程，避免主线程死锁
            // store 加载完成后通过 completion handler 信号通知
            description.shouldAddStoreAsynchronously = true

            description.setOption(true as NSNumber, forKey: NSMigratePersistentStoresAutomaticallyOption)
            description.setOption(true as NSNumber, forKey: NSInferMappingModelAutomaticallyOption)
            description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
            description.setOption(true as NSNumber, forKey: NSPersistentStoreRemoteChangeNotificationPostOptionKey)

            if cloudKitAvailable {
                description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(
                    containerIdentifier: CloudKitRuntimeAvailability.containerIdentifier
                )
            }
        }

        Self.loadStoreAllowingRecovery(container, logger: Self.recoveryLogger) { [weak self] error in
            guard let self else { return }
            if let error {
                // R01（2026-10-04 体检）：加载失败是可恢复状态，不再终止进程——
                // 记录失败原因、置终态并唤醒所有等待方；恢复门（StoreConflictRecoveryGate）
                // 在等待返回后如实说明并保留原库等待救援。破坏性重建必须有完整数据保护前提。
                Self.recoveryLogger.fault("Core Data 存储加载失败，原库保留并进入失败说明页：\(error.localizedDescription, privacy: .public)\n\((error as NSError).userInfo)")
                self.finishStoreLoading(error: error)
                return
            }
            // viewContext 的配置必须在主队列且不持状态锁执行。后台首建时，
            // 这些 setter 会同步等主队列；若主线程同时读 isReady 等状态锁，
            // 就形成「回调等主线程 ↔ 主线程等状态锁」的死锁。
            // 异步交给主队列，配置完成后才发布就绪，等待方不会看到半配置上下文。
            DispatchQueue.main.async {
                container.viewContext.automaticallyMergesChangesFromParent = true
                container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
                self.finishStoreLoading(error: nil)
            }
        }

        return container
    }

    /// 只在锁内交换状态，Core Data 调用和 continuation 唤醒均在锁外执行。
    private nonisolated func finishStoreLoading(error: Error?) {
        let continuations = lock.withLock {
            _storeLoadError = error
            _storeLoaded = error == nil
            _storeLoadSettled = true
            let waiting = _storeLoadContinuations
            _storeLoadContinuations = []
            return waiting
        }
        for continuation in continuations {
            continuation.resume()
        }
    }

    // MARK: - 存储装载与冲突恢复

    private nonisolated static let recoveryLogger = Logger(subsystem: "com.holo.app", category: "CoreDataRecovery")

    // MARK: - 打开前只读指纹预检（2026-10-26 共享库迁移乒乓数据事故）

    /// 指纹预检的拒绝原因。事故复盘（2026-10-26）：iPhone/iPad 版（Designed for iPad，
    /// 10-6 旧构建）与 HoloMac（当日新构建）实体集不同（59 vs 63），两构建交替打开
    /// 同一 App Group 库，各自的自动轻量迁移把 schema 来回翻转（联合表 Z_48TAGS ↔
    /// Z_44TAGS 重建、全实体重编号），打崩 CloudKit 镜像簿记（NSCKRecordMetadata 从
    /// 数千行掉到 191），镜像层随后在本地大规模误删（一秒 2035 个事务删 4814 行；
    /// 想法/交易整表消失）。侥幸的是 export 全程失败，删除未上云，iPhone 与云端完好。
    /// 收口原则：默认拒绝未知差异与降级；只放行经真实旧库回归验证的增量升级。
    /// 已知升级也必须先完成一致性备份，失败时绝不重建或清空原库。
    struct StoreFingerprintRejection: LocalizedError, Equatable {
        enum Reason: Equatable {
            /// 库文件存在但读不出模型指纹（Z_METADATA 缺失/不可解析）
            case unreadableMetadata(detail: String)
            /// 实体集合或版本哈希与当前模型不一致
            case mismatch(onlyInStore: [String], onlyInModel: [String], hashDifferences: [String])
        }
        let storePath: String
        let reason: Reason

        var errorDescription: String? {
            switch reason {
            case .unreadableMetadata(let detail):
                return String(localized: "本地数据库无法验证与当前版本的兼容性（\(detail)）。为保护记录，Holo 已停止打开数据库并原样保留文件。请复制此信息交给开发者排查，暂勿卸载或切换旧版本。")
            case .mismatch:
                return String(localized: "本地数据库与当前版本的数据结构不同，且不属于已验证的安全升级。为保护记录，Holo 已停止打开数据库并原样保留文件。请复制此信息交给开发者排查，暂勿卸载或切换旧版本。")
            }
        }
    }

    /// 打开前一次性只读预检：消除「校验一次、备份前再读一次」的 TOCTOU 漏备份窗口与重复建模开销。
    /// 返回 .success(verdict) = 新库（.identical）或经验证的向前安全升级；返回 .failure(error) = 拒开。
    nonisolated static func evaluateStorePreload(
        at url: URL,
        model: NSManagedObjectModel
    ) -> Result<CoreDataStoreUpgrade.Verdict, Error> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return .success(.identical) }
        guard let storeHashes = readStoreModelVersionHashes(at: url) else {
            // 建库半途被中断留下的空壳：没有任何表 = 没有任何记录，按新库继续建
            if isEmptyStoreShell(at: url) { return .success(.identical) }
            return .failure(StoreFingerprintRejection(
                storePath: url.path,
                reason: .unreadableMetadata(detail: "Z_METADATA 不可读")
            ))
        }
        let verdict = upgradeVerdict(store: storeHashes, model: model, storeURL: url)
        guard verdict != .rejected else {
            let modelHashes = model.entityVersionHashesByName
            return .failure(StoreFingerprintRejection(
                storePath: url.path,
                reason: .mismatch(
                    onlyInStore: storeHashes.keys.filter { modelHashes[$0] == nil }.sorted(),
                    onlyInModel: modelHashes.keys.filter { storeHashes[$0] == nil }.sorted(),
                    hashDifferences: storeHashes.keys
                        .filter { modelHashes[$0] != nil && storeHashes[$0] != modelHashes[$0] }
                        .sorted()
                )
            ))
        }
        return .success(verdict)
    }

    /// 打开前只读核对 store 的模型指纹与当前模型是否一致。
    /// 返回 nil = 新库、指纹一致、纯加表，或登记簿/列级核验认得的安全旧形态；
    /// 返回错误 = 拒绝打开。只做只读检查，绝不迁移、绝不改写库文件。
    nonisolated static func storeFingerprintRejection(
        at url: URL,
        model: NSManagedObjectModel
    ) -> Error? {
        if case .failure(let error) = evaluateStorePreload(at: url, model: model) {
            return error
        }
        return nil
    }

    /// 库指纹对当前模型的升级判定；
    /// 依次核对：一致 → 纯加表 → 登记簿历史形态（仅基于传入 model 本身倒推）→ SQLite 真实列结构纯增量自动核验 → 拒绝。
    nonisolated static func upgradeVerdict(
        store: [String: Data],
        model: NSManagedObjectModel,
        storeURL: URL? = nil
    ) -> CoreDataStoreUpgrade.Verdict {
        var shapes: [Int: [String: Data]] = [:]
        let isProductionModel = (model === sharedDataModel)
        let hashVerdict = CoreDataStoreUpgrade.verdict(store: store, model: model.entityVersionHashesByName) { index in
            if let shape = shapes[index] { return shape }
            let additions = CoreDataStoreUpgrade.additions(since: index)
            let shape: [String: Data]
            if isProductionModel {
                shape = CoreDataStack.shared.legacyModelHashes(removing: additions)
            } else {
                shape = legacyModelHashes(from: model, removing: additions)
            }
            shapes[index] = shape
            return shape
        }
        if hashVerdict != .rejected {
            return hashVerdict
        }
        if let storeURL,
           CoreDataStoreUpgrade.isSQLiteAdditiveSchemaUpgrade(at: storeURL, storeHashes: store, model: model) {
            return .additiveColumns
        }
        return .rejected
    }

    /// 基于传入的 model 副本剥离指定新增属性/关系并计算指纹（避免传入非生产模型时误用 sharedDataModel）。
    private nonisolated static func legacyModelHashes(
        from model: NSManagedObjectModel,
        removing additions: [String: Set<String>]
    ) -> [String: Data] {
        guard let copy = model.copy() as? NSManagedObjectModel else { return [:] }
        for (entityName, names) in additions {
            guard let entity = copy.entitiesByName[entityName] else { continue }
            entity.properties = entity.properties.filter { !names.contains($0.name) }
        }
        return copy.entityVersionHashesByName
    }

    /// 优先读取实时 WAL；无待合并 WAL 时才允许只读主文件。
    /// 系统 SQLite 在干净关闭、SHM 不存在时可能拒绝普通只读连接，
    /// 此时主文件已完整；有非空 WAL 或 WAL 状态不可读时绝不使用 immutable。
    nonisolated static func readStoreModelVersionHashes(at url: URL) -> [String: Data]? {
        if let hashes = readStoreModelVersionHashes(at: url, immutable: false) { return hashes }
        guard !storeHasPendingWAL(at: url) else { return nil }
        let hashes = readStoreModelVersionHashes(at: url, immutable: true)
        guard !storeHasPendingWAL(at: url) else { return nil }
        return hashes
    }

    /// 库文件在、但一张用户表都没有 = 建库事务提交前进程被打断留下的空壳。
    /// 事故（2026-12-10）：iOS 17/18 上 App 启动即崩，崩在建库途中，回滚后只剩 4KB 空文件
    /// 加回滚日志；修复崩溃后的新版本一启动就撞「Z_METADATA 不可读」保护闸，用户从闪退变成
    /// 永远停在「存储打不开」。空壳里不可能有记录（记录只能住在表里），按新库处理；
    /// 只要出现任何表就不算空壳，照常走指纹校验。
    nonisolated static func isEmptyStoreShell(at url: URL) -> Bool {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database else {
            sqlite3_close(database)
            return false
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM sqlite_master", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return false }
        return sqlite3_column_int(statement, 0) == 0
    }

    private nonisolated static func storeHasPendingWAL(at url: URL) -> Bool {
        let path = url.path + "-wal"
        guard FileManager.default.fileExists(atPath: path) else { return false }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else { return true }
        return size.uint64Value > 0
    }

    private nonisolated static func readStoreModelVersionHashes(at url: URL, immutable: Bool) -> [String: Data]? {
        let path = immutable ? url.absoluteString + "?immutable=1" : url.path
        let flags = immutable ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READONLY
        var database: OpaquePointer?
        guard sqlite3_open_v2(path, &database, flags, nil) == SQLITE_OK,
              let database else {
            sqlite3_close(database)
            return nil
        }
        defer { sqlite3_close(database) }
        // App Group 库会被小组件等进程并发读写（2026-10-31 审计 S2）：
        // 撞上瞬态写锁时等待重试，而不是把 SQLITE_BUSY 误判成「指纹不可读」整库拒开。
        sqlite3_busy_timeout(database, 3_000)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, "SELECT Z_PLIST FROM Z_METADATA LIMIT 1", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW,
              let blob = sqlite3_column_blob(statement, 0),
              sqlite3_column_bytes(statement, 0) > 0 else { return nil }
        let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0)))
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let metadata = plist as? [String: Any],
              let hashes = metadata["NSStoreModelVersionHashes"] as? [String: Data] else { return nil }
        return hashes
    }

    /// 打开前验证指纹；只允许「已有实体哈希全部不变 + 纯加表」或登记簿认得的已发版旧形态向前升级。
    /// 升级先做一致性备份；其他差异及所有加载失败都保留原库，不再自动重建空库。
    nonisolated static func loadStoreAllowingRecovery(
        _ container: NSPersistentContainer,
        logger: Logger,
        onFinish: @escaping (Error?) -> Void
    ) {
        storeWorkQueue.async(execute: DispatchWorkItem {
            if let storeURL = container.persistentStoreDescriptions.first?.url {
                switch evaluateStorePreload(at: storeURL, model: container.managedObjectModel) {
                case .failure(let rejection):
                    logger.fault("指纹预检拒绝打开（原库原地保留）：\(rejection.localizedDescription, privacy: .public)")
                    onFinish(rejection)
                    return
                case .success(let verdict):
                    if verdict != .identical {
                        do {
                            let backup = try CoreDataStoreUpgrade.makeBackup(of: storeURL)
                            logger.notice("增量升级（\(String(describing: verdict), privacy: .public)）：一致性备份已完成 \(backup.lastPathComponent, privacy: .public)")
                        } catch {
                            logger.fault("升级前备份失败，保留原库并停止装载：\(error.localizedDescription, privacy: .public)")
                            onFinish(error)
                            return
                        }
                    }
                }
            }
            container.loadPersistentStores { _, error in
                if let error {
                    logger.fault("存储装载失败，原库和升级备份均保留，不自动清库：\(error.localizedDescription, privacy: .public)")
                }
                onFinish(error)
            }
        })
    }

    /// 是否属于「模型指纹/迁移映射」失败族（134100 不兼容哈希、134130 找不到源模型、映射不匹配等）。
    /// 打开前指纹预检的拒绝（StoreFingerprintRejection）同属指纹不一致族。
    nonisolated static func isModelMismatch(_ error: Error) -> Bool {
        if error is StoreFingerprintRejection { return true }
        let nsError = error as NSError
        guard nsError.domain == NSCocoaErrorDomain else { return false }
        return (134100...134199).contains(nsError.code)
    }

    // MARK: - 任务分类字段升级的迁移门禁（2026-10-06 任务重构方案 §8.4-5）

    /// 已知升级源参考模型：全量模型副本剔除 TodoTask 的 importanceRaw/urgencyModeRaw
    /// 两个字段，即本次升级前的模型形态。仅用于迁移测试建库；
    /// 绝不用于装载真实 store（副本实例不注册 NSManagedObject 子类映射，避开 134020 族）。
    /// 注意：实体版本哈希在「共享模型 → copy → 改属性」路径上实测不稳定（内容相同、
    /// 哈希因缓存时序不同而不同），门禁识别不依赖哈希，走下面的 SQLite 列级识别。
    nonisolated static func makePreTaskClassificationModel() -> NSManagedObjectModel? {
        guard let legacy = sharedDataModel.copy() as? NSManagedObjectModel,
              let todoEntity = legacy.entitiesByName["TodoTask"] else { return nil }
        todoEntity.properties = todoEntity.properties.filter {
            $0.name != "importanceRaw" && $0.name != "urgencyModeRaw"
        }
        return legacy
    }

    /// store 是否为「本次任务分类字段升级前的已知旧库」（内容级识别）：
    /// ZTODOTASK 表存在、有基础列、且尚无两个新分类列。
    /// 迁移失败时命中本判定 → 原地保留并如实上报，不走备份重建空库分支
    /// （方案 §8.4-5 只针对此迁移收口；其余形态的指纹冲突仍走既有自动恢复策略）。
    nonisolated static func storeIsKnownPreTaskClassification(at url: URL) -> Bool {
        // 普通只读打开失败（WAL/SHM 缺失等）时退回 immutable 快照读：只读 schema 足够
        let attempts: [(path: String, flags: Int32)] = [
            (url.path, SQLITE_OPEN_READONLY),
            ("file:\(url.path)?immutable=1", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
        ]
        for attempt in attempts {
            var db: OpaquePointer?
            guard sqlite3_open_v2(attempt.path, &db, attempt.flags, nil) == SQLITE_OK, let db else {
                sqlite3_close(db)
                continue
            }
            defer { sqlite3_close(db) }
            let baseExists = scalarInt(db, sql: "SELECT COUNT(*) FROM pragma_table_info('ZTODOTASK') WHERE name = 'ZTITLE'") ?? 0
            guard baseExists > 0 else { return false }
            let newColumns = scalarInt(db, sql: "SELECT COUNT(*) FROM pragma_table_info('ZTODOTASK') WHERE name IN ('ZIMPORTANCERAW','ZURGENCYMODERAW')") ?? 2
            return newColumns == 0
        }
        return false
    }

    /// 只读单值查询（门禁内部用；失败返回 nil 不抛错——识别失败走既有恢复分支）
    nonisolated private static func scalarInt(_ db: OpaquePointer, sql: String) -> Int32? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            sqlite3_finalize(statement)
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int(statement, 0)
    }

    /// 冲突库备份结果（R02，2026-10-04 体检）：三件套各自的搬运结果必须完整上报。
    /// 主文件挪走而 WAL/SHM 落下时，未合并事务随旧文件丢失——只有全部成功才算
    /// 完整备份，才允许重建空库。
    struct ConflictBackupResult: Equatable {
        var movedFileURLs: [URL] = []
        var failedFiles: [String] = []
        var hasMainFile = false

        var isComplete: Bool { hasMainFile && failedFiles.isEmpty }
    }

    /// 把打不开的库三件套（sqlite/-wal/-shm）改名备份，返回逐文件结果。
    /// 备份名带时间戳，多次冲突各自留底互不覆盖。
    nonisolated static func backupIncompatibleStoreFiles(at url: URL, logger: Logger) -> ConflictBackupResult {
        moveStoreFiles(at: url, suffix: ".conflict-backup-", logger: logger)
    }

    /// 三件套改名备份的通用实现（冲突恢复与 Cloud 重拉共用）：
    /// 备份名 = 原名 + suffix + 时间戳，可由 stripBackupSuffix 逆转。
    nonisolated static func moveStoreFiles(at url: URL, suffix: String, logger: Logger) -> ConflictBackupResult {
        let fm = FileManager.default
        let stamp = Self.backupTimestampFormatter.string(from: Date())
        var result = ConflictBackupResult()
        for fileSuffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + fileSuffix)
            guard fm.fileExists(atPath: source.path) else { continue }
            let name = source.lastPathComponent
            let backup = source.deletingLastPathComponent()
                .appendingPathComponent(name + suffix + stamp)
            do {
                try fm.moveItem(at: source, to: backup)
                result.movedFileURLs.append(backup)
                if fileSuffix.isEmpty { result.hasMainFile = true }
            } catch {
                result.failedFiles.append(source.lastPathComponent)
                logger.error("备份 \(source.lastPathComponent, privacy: .public) 失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        return result
    }

    private nonisolated static let backupTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    // MARK: - Cloud 重拉（P2：从 iCloud 重新拉取全部数据，2026-10-06）

    nonisolated static let cloudRepullBackupSuffix = ".cloudrepull-backup-"

    /// P2·从 iCloud 重新拉取：卸载当前库 → 三件套备份（只保留最近一份）→ 重建空库。
    /// 空库的 CloudKit mirroring 没有服务端游标，会自动从云端全量导入——等同新设备首连。
    /// 备份完整性是硬前提：三件套没挪干净就把已挪走的挪回原位再抛错，绝不在中间态上重建空库。
    func backupAndRebuildStoreForCloudRepull() async throws -> [URL] {
        await waitUntilReady()
        guard let container = lock.withLock({ _persistentContainer }),
              let storeURL = container.persistentStoreDescriptions.first?.url else {
            throw CloudRepullError.storeUnavailable
        }

        // 卸载 store：同步关闭三件套文件句柄并停掉活跃 mirroring 会话；
        // 进程内其他读取都动态走 persistentContainer computed，清缓存后自动落到新容器
        try unloadStores(of: container)

        Self.removeCloudRepullBackups(around: storeURL)
        let backup = Self.moveStoreFiles(at: storeURL, suffix: Self.cloudRepullBackupSuffix, logger: Self.recoveryLogger)
        guard backup.isComplete else {
            // 已挪走的尽力挪回原位；回滚本身失败时仍如实报告备份不完整（原数据以备份文件形态留存）
            try? Self.revertBackupFiles(backup.movedFileURLs, logger: Self.recoveryLogger)
            throw CloudRepullError.backupIncomplete(failed: backup.failedFiles)
        }
        Self.recoveryLogger.notice("Cloud 重拉：已完整备份本机库（\(backup.movedFileURLs.count) 个文件），重建空库等待云端全量导入")

        try await rebuildContainerAfterStoreSwap()
        return backup.movedFileURLs
    }

    /// P2·回滚：丢弃重拉产生的新库，把备份三件套放回原位并重建。
    func restoreStoreFromCloudRepullBackup(_ backupFiles: [URL]) async throws {
        await waitUntilReady()
        guard let container = lock.withLock({ _persistentContainer }),
              let storeURL = container.persistentStoreDescriptions.first?.url else {
            throw CloudRepullError.storeUnavailable
        }

        try unloadStores(of: container)

        // 丢弃当前库三件套（重拉产生的新库）；删不掉时后续挪回会失败并如实抛错
        for fileSuffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: storeURL.path + fileSuffix)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        try Self.revertBackupFiles(backupFiles, logger: Self.recoveryLogger)
        Self.recoveryLogger.notice("Cloud 重拉：已恢复重拉前的本机库备份")

        try await rebuildContainerAfterStoreSwap()
    }

    /// 卸载容器的全部 store：同步关闭文件句柄（之后文件改名/删除才干净），
    /// 同时清空 viewContext 待处理更改。
    private func unloadStores(of container: NSPersistentContainer) throws {
        container.viewContext.reset()
        let coordinator = container.persistentStoreCoordinator
        for store in coordinator.persistentStores {
            try coordinator.remove(store)
        }
    }

    /// 清空容器缓存并触发懒重建（新库装载 + CloudKit mirroring 启动），等待新库 settle
    private func rebuildContainerAfterStoreSwap() async throws {
        lock.withLock {
            _persistentContainer = nil
            _storeLoaded = false
            _storeLoadSettled = false
            _storeLoadError = nil
        }
        _ = persistentContainer
        await waitUntilReady()
        if let error = storeLoadError() {
            throw CloudRepullError.rebuildFailed(error)
        }
    }

    /// 把备份三件套按命名规则逆转回原名（原名 = 备份名去掉「suffix + 时间戳」尾段）
    nonisolated static func revertBackupFiles(_ backupURLs: [URL], logger: Logger) throws {
        for backup in backupURLs {
            let name = backup.lastPathComponent
            guard let range = name.range(of: cloudRepullBackupSuffix) else { continue }
            let originalName = String(name[..<range.lowerBound])
            let destination = backup.deletingLastPathComponent().appendingPathComponent(originalName)
            do {
                try FileManager.default.moveItem(at: backup, to: destination)
            } catch {
                logger.fault("Cloud 重拉备份恢复失败：\(name) → \(originalName)：\(error.localizedDescription, privacy: .public)")
                throw CloudRepullError.restoreFailed(name)
            }
        }
    }

    /// 只保留最近一份重拉备份：开始新备份前清掉历史重拉备份（含三件套各文件）
    nonisolated static func removeCloudRepullBackups(around storeURL: URL) {
        let directory = storeURL.deletingLastPathComponent()
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for file in files where file.contains(cloudRepullBackupSuffix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    // MARK: - 冲突恢复用户可见状态（D03，2026-10-04 体检）

    /// 冲突恢复事件：发生时间 + 备份文件路径。落库目录内的标记文件（App Group 共享，
    /// 主 App / 扩展进程谁触发恢复都能记录）；用户确认后删除标记。
    struct ConflictRecoveryEvent: Equatable {
        let occurredAt: Date
        let backupFileURLs: [URL]
    }

    private nonisolated static var conflictRecoveryMarkerURL: URL? {
        #if canImport(UIKit)
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            return nil
        }
        return container.appendingPathComponent("store-conflict-recovery.json", isDirectory: false)
        #else
        // macOS：标记与库同目录（HoloStore），不触碰 group 目录（TCC，见
        // sharedStoreURL 注释）
        return sharedStoreURL.deletingLastPathComponent()
            .appendingPathComponent("store-conflict-recovery.json", isDirectory: false)
        #endif
    }

    nonisolated static func pendingConflictRecoveryEvent() -> ConflictRecoveryEvent? {
        guard let url = conflictRecoveryMarkerURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(MarkerPayload.self, from: data) else { return nil }
        let fm = FileManager.default
        let backups = decoded.backupFileNames
            .map { url.deletingLastPathComponent().appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0.path) }
        return ConflictRecoveryEvent(occurredAt: decoded.occurredAt, backupFileURLs: backups)
    }

    /// 用户已知晓恢复事件（看过说明/导出过备份）后清除标记
    nonisolated static func acknowledgeConflictRecovery() {
        guard let url = conflictRecoveryMarkerURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 落恢复标记：备份清单直接来自本次备份结果——R02 修复旧实现的目录前缀扫描
    /// （`store.sqlite.conflict-backup-` 前缀匹配不到 `-wal`/`-shm` 备份，
    /// 导出清单会漏掉 WAL 中尚未合并的内容）。
    private nonisolated static func recordConflictRecoveryMarker(storeURL: URL?, backup: ConflictBackupResult, logger: Logger) {
        guard storeURL != nil, let markerURL = conflictRecoveryMarkerURL else {
            logger.error("冲突恢复标记写入失败：无法定位标记路径")
            return
        }
        let payload = MarkerPayload(
            occurredAt: Date(),
            backupFileNames: backup.movedFileURLs.map(\.lastPathComponent)
        )
        do {
            let data = try JSONEncoder().encode(payload)
            try data.write(to: markerURL, options: .atomic)
        } catch {
            logger.error("冲突恢复标记写入失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private struct MarkerPayload: Codable {
        let occurredAt: Date
        let backupFileNames: [String]
    }

    /// 全进程唯一数据模型实例：真栈与测试栈必须共享同一份 NSManagedObjectModel。
    /// 多份实例（即使内容完全相同）会让 NSManagedObject 子类→实体映射出现全局歧义，
    /// 装载次数一多即触发系统层「模型不兼容 134020」——fetch 失败被 try? 吞成 nil 的假失败
    /// （2026-09-16/17 测试域三轮复发，R4-1 B 政策完全体；生产仅 buildContainer 调一次，行为不变）。
    private static let sharedDataModel: NSManagedObjectModel = CoreDataStack.shared.makeDataModel()

    nonisolated func createDataModel() -> NSManagedObjectModel {
        Self.sharedDataModel
    }

    /// 升级登记簿倒推：全新构建一份模型（不碰全进程共享实例），删去指定的新增属性/关系，得到旧版形态。
    /// 这份模型只用于算指纹（测试另用它造旧库），生产中绝不装载；类名一律改回 NSManagedObject，
    /// 免与共享模型争抢子类映射（134020 族）。删关系时同步断开对端反向引用，模型才自洽
    /// （对端实体都是更晚加的表，不参与旧库比对）。
    nonisolated func legacyDataModel(removing additions: [String: Set<String>]) -> NSManagedObjectModel {
        let model = makeDataModel()
        for entity in model.entities {
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        }
        for entity in model.entities {
            guard let names = additions[entity.name ?? ""] else { continue }
            for case let relation as NSRelationshipDescription in entity.properties where names.contains(relation.name) {
                relation.inverseRelationship?.inverseRelationship = nil
            }
            entity.properties = entity.properties.filter { !names.contains($0.name) }
        }
        return model
    }

    nonisolated func legacyModelHashes(removing additions: [String: Set<String>]) -> [String: Data] {
        legacyDataModel(removing: additions).entityVersionHashesByName
    }

    /// 通过代码创建 Core Data 数据模型（仅由 sharedDataModel 惰性初始化调用一次）
    /// - Returns: NSManagedObjectModel
    private nonisolated func makeDataModel() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        var entities: [NSEntityDescription] = []
        let goalEntity = createGoalEntity()
        // 先创建 Thought 实体，取出 thoughtEntity 供 Todo 建立 sourceThought 关联
        let thoughtEntities = createThoughtEntities()
        let thoughtEntity = thoughtEntities[0]
        entities.append(contentsOf: createFinanceEntities())
        entities.append(contentsOf: createHabitEntities(goalEntity: goalEntity))
        entities.append(contentsOf: createTodoEntities(goalEntity: goalEntity, thoughtEntity: thoughtEntity))
        entities.append(contentsOf: thoughtEntities)
        entities.append(contentsOf: createChatEntities())
        entities.append(contentsOf: createSyncEntities())
        entities.append(createUserPreferenceEntity())
        entities.append(createUserAvatarEntity())
        // 分类学习（映射 + 归纳规则）：原先只存 UserDefaults，卸载即丢，迁入同步实体
        entities.append(createCategoryMappingRecordEntity())
        entities.append(createCategoryInductionRuleEntity())
        entities.append(createMemoryInsightEntity())
        entities.append(createMemoryInsightFeedbackEntity())
        entities.append(contentsOf: HoloMemoryManagedObjectModelFactory.makeEntities())
        // 纪念日模块使用程序化 Core Data 模型；必须在首屏仓库查询前注册实体。
        entities.append(createAnniversaryEntity())
        entities.append(createAnniversaryRingEntity())
        entities.append(goalEntity)
        // 量化目标手动记录（goalId 外键关联 Goal，不建 relationship）
        entities.append(createGoalMetricLogEntity())
        // LifePlan 计划台账（六对象，ID 外键、无跨域关系）
        entities.append(contentsOf: createLifePlanEntities())
        entities.append(contentsOf: CoreDataStack.createScheduleEntities())
        // 回收站清空批次（数据清理功能）
        entities.append(contentsOf: createRecycleBinEntities())
        // Matter「进行中的事」四实体（ID 逻辑外键、无跨域关系）
        entities.append(contentsOf: createMatterEntities())
        // 任务「分步推进」三实体（ID 逻辑外键、无跨域关系；2026-09-25 实施规格 §7.2）
        entities.append(contentsOf: createTaskExecutionEntities())
        // 目标共创会话与决策版本（ID 逻辑外键；payload 版本化信封）
        entities.append(contentsOf: createGoalWorkshopEntities())
        // 「今天减负」当日计划版本（ID 逻辑外键；ADR-02 不可变完整版本）
        entities.append(contentsOf: createTodayPlanEntities())
        // 贴纸与跨模块视觉素材三实体（纯加表；素材/位置版本/删除墓碑，2026-11-16 方案 02 §4）
        entities.append(contentsOf: CoreDataStack.createVisualAssetEntities())
        // 专注（番茄钟）会话（纯加表；ID 逻辑外键，2026-12-04）
        entities.append(contentsOf: createFocusEntities())
        // 购物小账明细与元数据（纯加表；ID 逻辑外键关联 Transaction，零改动既有表，2026-12-20）
        entities.append(contentsOf: createReceiptLineItemEntities())
        model.entities = entities
        return model
    }

    // MARK: - Store 位置（App Group 共享区）

    /// App Group 标识（与小组件等扩展共享的数据区，须与 entitlements 一致）
    static let appGroupIdentifier = "group.com.tangyuxuan.holo-app"

    /// 数据库应处的位置：App Group 共享区（小组件等扩展进程可直接读写）
    nonisolated static var sharedStoreURL: URL {
        #if canImport(UIKit)
        if let groupRoot = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return groupRoot.appendingPathComponent("HoloDataModel.sqlite")
        }
        // App Group 不可用的环境（部分单元测试宿主）：退回旧沙盒路径
        return URL.documentsDirectory.appendingPathComponent("HoloDataModel.sqlite")
        #else
        // macOS：App Group 是 iOS 概念。macOS 上跨 App 访问 group 目录需 TCC
        // 授权——开发构建每次重签都重新弹授权，未决期间 containerURL()/open()
        // 无限挂起（2026-10-27 全天启动假死/权限弹窗循环/Z_METADATA 时好时坏
        // 的唯一根源）。Mac 版因此彻底不碰 group 目录：私有 Application Support
        // 存储本地库，数据经 CloudKit 云端同步（等同新设备首连全量导入）。
        let dir = URL.applicationSupportDirectory
            .appendingPathComponent("HoloStore", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("HoloDataModel.sqlite")
        #endif
    }

    /// 1.0.3 之前的旧位置（沙盒 Documents），升级用户的数据仍在那里
    nonisolated static var legacyStoreURL: URL {
        URL.documentsDirectory.appendingPathComponent("HoloDataModel.sqlite")
    }

    /// 决定本次装载用哪个库：
    /// 共享区已有库 → 直接用；旧址有库 → 先整体搬进共享区（失败留在旧址，绝不落到空库）；
    /// 两处都无 → 全新安装，直接在共享区建库。
    nonisolated static func resolveStoreURLForMigration(model: NSManagedObjectModel) -> URL {
        #if !canImport(UIKit)
        // macOS：不搬任何旧库（沙盒 Documents/group 目录里可能是历史损坏库，
        // 见 sharedStoreURL 注释）；Mac 数据唯一来源是 CloudKit 云端导入。
        return sharedStoreURL
        #else
        let fm = FileManager.default
        let newURL = sharedStoreURL
        let oldURL = legacyStoreURL
        guard newURL != oldURL else { return newURL }

        if fm.fileExists(atPath: newURL.path) { return newURL }
        guard fm.fileExists(atPath: oldURL.path) else {
            try? fm.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            return newURL
        }

        do {
            try migrateStore(at: oldURL, to: newURL, model: model)
            // 旧文件原地保留，作为本次搬家的回退底稿（后续版本再清理）
            return newURL
        } catch {
            return oldURL
        }
        #endif
    }

    /// 搬迁整个 SQLite 存储，保留 CloudKit 映射及记录身份。
    /// migratePersistentStore 会重建对象身份，导致云端原记录再次导入形成副本。
    nonisolated static func migrateStore(at oldURL: URL, to newURL: URL, model: NSManagedObjectModel) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mover = NSPersistentStoreCoordinator(managedObjectModel: model)
        try mover.replacePersistentStore(
            at: newURL,
            destinationOptions: nil,
            withPersistentStoreFrom: oldURL,
            sourceOptions: [NSReadOnlyPersistentStoreOption: true],
            type: .sqlite
        )
    }

    /// 主上下文（用于 UI 操作）
    nonisolated var viewContext: NSManagedObjectContext {
        persistentContainer.viewContext
    }
    
    // MARK: - Initialization

    /// 私有初始化方法（单例模式）
    nonisolated private init() {}

    /// 触发异步 store 加载，不阻塞调用线程（在 HoloApp.init() 中调用）
    func prepareIfNeeded() {
        let shouldStart = lock.withLock {
            guard !_containerBuildScheduled else { return false }
            _containerBuildScheduled = true
            return true
        }
        guard shouldStart else { return }
        Self.storeWorkQueue.async { _ = self.persistentContainer }
    }

    /// 等待 store 加载完毕（在 HomeView.task 中 await 调用）
    /// 若 store 已加载则立即返回；否则挂起当前协程直到 loadPersistentStores 完成。
    /// R01（2026-10-04 体检）：失败也是终态——等待方会被唤醒而不是永久挂起；
    /// 失败原因经 storeLoadError() 查询，由恢复门如实展示。
    func waitUntilReady() async {
        prepareIfNeeded()

        let didLoad = lock.withLock {
            _storeLoaded
        }
        if didLoad {
            return
        }
        // 失败终态：不再挂起，让调用方尽快继续（随后各自暴露失败状态）
        let settled = lock.withLock {
            _storeLoadSettled
        }
        if settled {
            return
        }

        await withCheckedContinuation { continuation in
            let shouldResume = lock.withLock {
                if _storeLoaded || _storeLoadSettled {
                    return true
                }
                _storeLoadContinuations.append(continuation)
                return false
            }

            if shouldResume {
                continuation.resume()
            }
        }
    }

    /// 存储加载失败原因（R01）；nil = 成功或尚未到终态。恢复门据此向用户说明。
    nonisolated func storeLoadError() -> Error? {
        lock.withLock { _storeLoadError }
    }

    /// 仅在加载进入失败终态时重置并重试装载（应对小组件瞬态锁冲突或偶发备份繁忙，避免卡死用户主流程）。
    /// 若并发调用时另一路正在加载中，也一律等待该次加载到达终态后再返回，杜绝上层状态机卡死在加载页。
    func retryLoadIfFailed() async {
        let alreadyReady = lock.withLock { () -> Bool in
            if _storeLoaded { return true }
            if _storeLoadSettled, _storeLoadError != nil {
                _persistentContainer = nil
                _storeLoaded = false
                _storeLoadSettled = false
                _storeLoadError = nil
                _containerBuildScheduled = false
            }
            return false
        }
        guard !alreadyReady else { return }
        await waitUntilReady()
    }

    // MARK: - Context Management
    
    /// 创建新的后台上下文
    /// 用于执行耗时的数据操作，避免阻塞主线程
    nonisolated func newBackgroundContext() -> NSManagedObjectContext {
        let context = persistentContainer.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        return context
    }
    
    /// 执行后台任务
    /// 在后台上下文中执行闭包，完成后自动保存
    nonisolated func performBackgroundTask<T>(_ block: @escaping (NSManagedObjectContext) throws -> T) async throws -> T {
        await waitUntilReady()
        if let error = storeLoadError() { throw error }
        return try await withCheckedThrowingContinuation { continuation in
            persistentContainer.performBackgroundTask { context in
                do {
                    let result = try block(context)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    
    // MARK: - Save Operations
    
    /// 保存主上下文
    /// 将更改写入持久化存储
    func save() throws {
        let context = viewContext
        if context.hasChanges {
            try context.save()
        }
    }

    #if DEBUG
    /// Debug 专用：验证 CloudKit schema 是否兼容当前 Core Data 模型（不上传到 CloudKit）
    func validateCloudKitSchemaDryRun() throws {
        guard let container = _persistentContainer as? NSPersistentCloudKitContainer else {
            return
        }
        try container.initializeCloudKitSchema(options: [.dryRun, .printSchema])
    }
    #endif
    
    /// 保存指定上下文
    func save(_ context: NSManagedObjectContext) throws {
        if context.hasChanges {
            try context.save()
        }
    }
    
    // MARK: - Reset
    
    /// 重置数据栈（用于开发调试）
    /// 警告：这将删除所有数据
    func reset() throws {
        let coordinator = persistentContainer.persistentStoreCoordinator
        
        // 删除所有存储
        for store in coordinator.persistentStores {
            try coordinator.destroyPersistentStore(
                at: store.url ?? URL(fileURLWithPath: "/dev/null"),
                type: NSPersistentStore.StoreType(rawValue: store.type),
                options: nil
            )
        }
        
        // 重新加载存储
        persistentContainer.loadPersistentStores { _, error in
            if let error = error {
                fatalError("Core Data 重置失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 软删除属性工具

    /// 统一软删除属性集（deletedAt / deletedBatchId），供各实体工厂接入。
    /// attributes 会放进实体 properties，两个属性实例可直接引用到索引字典；
    /// 同一实体只调用一次，保证 properties 与索引引用同一批实例。
    struct SoftDeleteAttributeSet {
        let deletedAt: NSAttributeDescription
        let deletedBatchId: NSAttributeDescription
        var attributes: [NSAttributeDescription] { [deletedAt, deletedBatchId] }
    }

    nonisolated static func makeSoftDeleteAttributes() -> SoftDeleteAttributeSet {
        let deletedAt = NSAttributeDescription()
        deletedAt.name = "deletedAt"
        deletedAt.attributeType = .dateAttributeType
        deletedAt.isOptional = true

        let deletedBatchId = NSAttributeDescription()
        deletedBatchId.name = "deletedBatchId"
        deletedBatchId.attributeType = .UUIDAttributeType
        deletedBatchId.isOptional = true

        return SoftDeleteAttributeSet(deletedAt: deletedAt, deletedBatchId: deletedBatchId)
    }

    // MARK: - 程序化模型索引工具

    /// 为程序化定义的实体批量设置单属性索引，替代已弃用的 NSAttributeDescription.isIndexed。
    /// - Parameters:
    ///   - entity: 目标实体（需已设置 properties）
    ///   - indexes: 索引名 → 属性 的映射；每个属性生成一个 binary 排序的单列索引
    nonisolated static func applyIndexes(
        to entity: NSEntityDescription,
        on indexes: [String: NSPropertyDescription]
    ) {
        guard !indexes.isEmpty else { return }
        let entityName = entity.name ?? "Entity"
        // 按索引名排序后再生成：字典遍历顺序跨进程/跨平台不稳定（2026-10-26 双平台
        // 模型一致性核查时收口），排序保证同源码任何进程构建出的索引序列完全一致。
        entity.indexes = indexes.sorted { $0.key < $1.key }.map { indexName, property in
            NSFetchIndexDescription(
                name: "\(entityName)_\(indexName)_idx",
                elements: [NSFetchIndexElementDescription(property: property, collationType: .binary)]
            )
        }
    }
}

// MARK: - Helper Extensions

extension NSManagedObjectContext {
    /// 批量插入对象
    /// 提高大量数据插入时的性能
    func batchInsert<T: NSManagedObject>(
        entities: [T],
        batchSize: Int = 100
    ) throws {
        for (index, entity) in entities.enumerated() {
            insert(entity)
            
            // 每 batchSize 条保存一次，避免内存占用过高
            if (index + 1) % batchSize == 0 {
                try save()
                refreshAllObjects()
            }
        }
        
        // 保存剩余数据
        if !hasChanges {
            try save()
        }
    }
}

/// Cloud 重拉（P2）的失败形态：每一条都如实对应一个可诊断的断点，
/// 不用笼统的 unknown error 掩盖具体环节。
enum CloudRepullError: LocalizedError {
    /// 容器/库地址不可得（理论上仅出现在启动未完成的极短窗口）
    case storeUnavailable
    /// 三件套没备份完整：绝不允许在此状态重建空库（原文件已尝试挪回）
    case backupIncomplete(failed: [String])
    /// 备份文件恢复失败（文件名）：当前库已被丢弃，这是最严重的状态，需要人工救援
    case restoreFailed(String)
    /// 重建后的新库装载失败（底层错误）
    case rebuildFailed(Error)

    var errorDescription: String? {
        switch self {
        case .storeUnavailable:
            return String(localized: "本机数据库尚未就绪，请稍后重试")
        case .backupIncomplete(let failed):
            return String(localized: "备份本机数据未完成（") + failed.joined(separator: ", ") + String(localized: "），已保持原样，未做任何改动")
        case .restoreFailed(let file):
            return String(localized: "恢复备份失败（") + file + String(localized: "），请勿退出本页并联系支持")
        case .rebuildFailed(let error):
            return String(localized: "重建本机数据库失败：") + error.localizedDescription
        }
    }
}
