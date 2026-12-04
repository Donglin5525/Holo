//
//  ScreenshotCaptureResultStore.swift
//  Holo
//
//  全能截图捕捉 · 本地结果、复核草案与 10 分钟可撤回/互转证据存储
//  不新增 CloudKit/CoreData schema：纯文件存储（7 天结果/草稿自动过期，短期证据 10 分钟过期）。
//

import Foundation

extension Notification.Name {
    static let screenshotCaptureDidUpdate = Notification.Name("ScreenshotCaptureDidUpdate")
}

actor ScreenshotCaptureResultStore {

    static let shared = ScreenshotCaptureResultStore()

    private let maxResults = 60
    private let retentionSeconds: TimeInterval = 7 * 24 * 60 * 60
    private let quickUndoEvidenceTTL: TimeInterval = 10 * 60

    enum StoredOutcomeKind: String, Codable, Sendable {
        case committed
        case duplicate
        case needsReview
        case rejected
        case failed
        case undone
    }

    struct StoredResult: Codable, Sendable, Identifiable {
        let id: UUID
        let createdAt: Date
        var kind: StoredOutcomeKind
        var targetKind: ScreenshotCaptureTargetKind?
        var reasonCode: String?
        var title: String?
        var summaryText: String?
        var sourceKey: String?
        var transactionIDs: [UUID]
        var taskIDs: [UUID]
        var thoughtID: UUID?
        var draftID: UUID?
        var attachedOriginalImage: Bool
        var editableText: String?
        var undoneAt: Date?
    }

    private init() {}

    // MARK: - 存储根目录

    nonisolated static var rootDirectory: URL {
        let fm = FileManager.default
        let base = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.tangyuxuan.holo-app")
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base.appendingPathComponent("ScreenshotCapture", isDirectory: true)
    }

    private nonisolated static var resultsURL: URL {
        rootDirectory.appendingPathComponent("results.json")
    }

    private nonisolated static var draftsDirectory: URL {
        rootDirectory.appendingPathComponent("drafts", isDirectory: true)
    }

    private nonisolated static var evidenceDirectory: URL {
        rootDirectory.appendingPathComponent("evidence", isDirectory: true)
    }

    private nonisolated static var quickEvidenceDirectory: URL {
        rootDirectory.appendingPathComponent("quick_evidence", isDirectory: true)
    }

    // MARK: - 结果流读写

    nonisolated func loadResultsSync(now: Date = Date()) -> [StoredResult] {
        guard let data = try? Data(contentsOf: Self.resultsURL),
              let decoded = try? JSONDecoder().decode([StoredResult].self, from: data) else {
            return []
        }
        return decoded.filter { now.timeIntervalSince($0.createdAt) <= retentionSeconds }
    }

    func append(result: StoredResult, quickEvidenceJPEG: Data? = nil, now: Date = Date()) {
        ensureDirectories()
        var list = loadResultsSync(now: now)
        list.insert(result, at: 0)
        if list.count > maxResults {
            list = Array(list.prefix(maxResults))
        }
        saveResults(list)

        if let quickEvidenceJPEG, result.kind == .committed {
            try? quickEvidenceJPEG.write(to: quickEvidenceURL(for: result.id), options: .atomic)
        }
        cleanupExpiredFiles(now: now)
        Self.notifyChanged()
    }

    func findResult(id: UUID) -> StoredResult? {
        loadResultsSync().first { $0.id == id }
    }

    func findCommitted(sourceKey: String) -> StoredResult? {
        guard !sourceKey.isEmpty else { return nil }
        return loadResultsSync().first {
            $0.kind == .committed && $0.undoneAt == nil && $0.sourceKey == sourceKey
        }
    }

    func markUndone(resultID: UUID, now: Date = Date()) {
        var list = loadResultsSync(now: now)
        guard let index = list.firstIndex(where: { $0.id == resultID }) else { return }
        list[index].kind = .undone
        list[index].undoneAt = now
        saveResults(list)
        try? FileManager.default.removeItem(at: quickEvidenceURL(for: resultID))
        Self.notifyChanged()
    }

    func updateConverted(
        resultID: UUID,
        newTargetKind: ScreenshotCaptureTargetKind,
        title: String,
        summaryText: String,
        taskIDs: [UUID],
        thoughtID: UUID?,
        transactionIDs: [UUID]
    ) {
        var list = loadResultsSync()
        guard let index = list.firstIndex(where: { $0.id == resultID }) else { return }
        list[index].targetKind = newTargetKind
        list[index].title = title
        list[index].summaryText = summaryText
        list[index].taskIDs = taskIDs
        list[index].thoughtID = thoughtID
        list[index].transactionIDs = transactionIDs
        saveResults(list)
        Self.notifyChanged()
    }

    func loadQuickEvidenceJPEG(resultID: UUID) -> Data? {
        try? Data(contentsOf: quickEvidenceURL(for: resultID))
    }

    // MARK: - 复核草稿与证据图

    func saveDraft(_ snapshot: ScreenshotCaptureReviewSnapshot, evidenceJPEG: Data?) {
        ensureDirectories()
        if let encoded = try? JSONEncoder().encode(snapshot) {
            try? encoded.write(to: draftURL(for: snapshot.draftID), options: .atomic)
        }
        if let evidenceJPEG {
            try? evidenceJPEG.write(to: evidenceURL(for: snapshot.draftID), options: .atomic)
        }
        Self.notifyChanged()
    }

    nonisolated func loadDraftsSync(now: Date = Date()) -> [ScreenshotCaptureReviewSnapshot] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: Self.draftsDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        return urls.compactMap { url -> ScreenshotCaptureReviewSnapshot? in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let draft = try? decoder.decode(ScreenshotCaptureReviewSnapshot.self, from: data),
                  now.timeIntervalSince(draft.createdAt) <= retentionSeconds else {
                return nil
            }
            return draft
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    nonisolated func loadDraftSync(id: UUID, now: Date = Date()) -> ScreenshotCaptureReviewSnapshot? {
        loadDraftsSync(now: now).first { $0.draftID == id }
    }

    nonisolated func loadEvidenceImageDataSync(draftID: UUID) -> Data? {
        let url = Self.evidenceDirectory.appendingPathComponent("\(draftID.uuidString).jpg")
        return try? Data(contentsOf: url)
    }

    func discardDraft(draftID: UUID) {
        try? FileManager.default.removeItem(at: draftURL(for: draftID))
        try? FileManager.default.removeItem(at: evidenceURL(for: draftID))
        Self.notifyChanged()
    }

    // MARK: - 内部文件清理

    private func ensureDirectories() {
        let fm = FileManager.default
        for dir in [Self.rootDirectory, Self.draftsDirectory, Self.evidenceDirectory, Self.quickEvidenceDirectory] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func saveResults(_ list: [StoredResult]) {
        if let encoded = try? JSONEncoder().encode(list) {
            try? encoded.write(to: Self.resultsURL, options: .atomic)
        }
    }

    private func cleanupExpiredFiles(now: Date) {
        let fm = FileManager.default
        if let draftFiles = try? fm.contentsOfDirectory(at: Self.draftsDirectory, includingPropertiesForKeys: [.creationDateKey]) {
            for url in draftFiles {
                let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? now
                if now.timeIntervalSince(created) > retentionSeconds {
                    let idName = url.deletingPathExtension().lastPathComponent
                    try? fm.removeItem(at: url)
                    try? fm.removeItem(at: Self.evidenceDirectory.appendingPathComponent("\(idName).jpg"))
                }
            }
        }
        if let quickFiles = try? fm.contentsOfDirectory(at: Self.quickEvidenceDirectory, includingPropertiesForKeys: [.creationDateKey]) {
            for url in quickFiles {
                let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? now
                if now.timeIntervalSince(created) > quickUndoEvidenceTTL {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    private func draftURL(for id: UUID) -> URL {
        Self.draftsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private func evidenceURL(for id: UUID) -> URL {
        Self.evidenceDirectory.appendingPathComponent("\(id.uuidString).jpg")
    }

    private func quickEvidenceURL(for id: UUID) -> URL {
        Self.quickEvidenceDirectory.appendingPathComponent("\(id.uuidString).jpg")
    }

    nonisolated private static func notifyChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .screenshotCaptureDidUpdate, object: nil)
        }
    }
}
