//
//  ThoughtVoiceTranscriptInsertionTests.swift
//  HoloTests
//
//  观点语音输入插入规则测试
//

import XCTest
import SwiftUI
import UIKit
@testable import Holo

final class ThoughtVoiceTranscriptInsertionTests: XCTestCase {

    func testRestoreAndUndoOnlyReplaceInsertedRangeEvenWithDuplicateText() throws {
        let prefix = "前面🙂我有点犹豫。\n"
        let polished = "我有点犹豫。"
        let original = "嗯，我现在其实有点犹豫。"
        let suffix = "\n后面的笔记"
        let document = prefix + polished + suffix
        let receipt = ThoughtVoiceReplacement(
            expectedDocument: document,
            range: NSRange(location: prefix.utf16.count, length: polished.utf16.count),
            alternate: original,
            status: .polished
        )

        let restored = try XCTUnwrap(receipt.reversing(in: document))
        XCTAssertEqual(restored.expectedDocument, prefix + original + suffix)
        XCTAssertEqual(restored.status, .restored)
        XCTAssertEqual(restored.reversing(in: restored.expectedDocument)?.expectedDocument, document)
        XCTAssertNil(receipt.reversing(in: document + "后续修改"))
    }

    @MainActor
    func testEditorSwapsAndPreservesReadOnlyNoticeAfterManualEdit() {
        let surrounding = "🙂前文\n\n后文"
        var boundText = surrounding
        let binding = Binding(get: { boundText }, set: { boundText = $0 })
        let coordinator = MarkdownTextView.Coordinator(
            text: binding, triggerContext: .constant(nil), selectedToken: .constant(nil)
        )
        let editor = UITextView()
        editor.attributedText = MarkdownTextView.makeAttributedText(from: surrounding)
        editor.selectedRange = NSRange(location: "🙂前文\n".utf16.count, length: 0)
        let draft = VoiceTranscriptSubmission(text: "我有点犹豫。", originalToRestore: "嗯，我有点犹豫。")
        var notice: ThoughtVoiceNoticeMode?
        coordinator.onVoiceNoticeChange = { notice = $0 }
        coordinator.perform(action: .insertVoiceTranscript(draft), on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, "🙂前文\n我有点犹豫。\n后文")
        XCTAssertEqual(notice, .polished(originalText: "嗯，我有点犹豫。", canSwap: true))

        editor.selectedRange = NSRange(location: 0, length: 0)
        coordinator.perform(action: .swapVoiceTranscript, on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, "🙂前文\n嗯，我有点犹豫。\n后文")
        XCTAssertEqual(notice, .restored(polishedText: "我有点犹豫。", canSwap: true))
        coordinator.perform(action: .swapVoiceTranscript, on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, "🙂前文\n我有点犹豫。\n后文")
        XCTAssertEqual(notice, .polished(originalText: "嗯，我有点犹豫。", canSwap: true))

        // 手改正文后：保留原文仅供对照与复制，禁止再覆盖正文
        editor.textStorage.append(NSAttributedString(string: "手改"))
        coordinator.textViewDidChange(editor)
        XCTAssertEqual(notice, .polished(originalText: "嗯，我有点犹豫。", canSwap: false))
        coordinator.perform(action: .swapVoiceTranscript, on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, "🙂前文\n我有点犹豫。\n后文手改")

        // 用户显式点关闭后才收起
        coordinator.perform(action: .dismissVoiceReplacement, on: editor, markdown: binding)
        XCTAssertNil(notice)
    }

    @MainActor
    func testFailedSummaryRetryUpgradesInPlaceOrPreservesAfterManualEdit() {
        var boundText = ""
        let binding = Binding(get: { boundText }, set: { boundText = $0 })
        let coordinator = MarkdownTextView.Coordinator(
            text: binding, triggerContext: .constant(nil), selectedToken: .constant(nil)
        )
        let editor = UITextView()
        var notice: ThoughtVoiceNoticeMode?
        coordinator.onVoiceNoticeChange = { notice = $0 }

        // 场景 A：未手改时重试整理成功，原地升级为整理稿且支持换回原文
        let failed = VoiceTranscriptSubmission(
            text: "嗯，后天三点开会。",
            originalToRestore: nil,
            failedSummarySource: "嗯，后天三点开会。"
        )
        coordinator.perform(action: .insertVoiceTranscript(failed), on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, "嗯，后天三点开会。")
        XCTAssertEqual(notice, .summaryFailed(originalText: "嗯，后天三点开会。", isRetrying: false))

        coordinator.perform(action: .replaceVoiceTranscriptWithPolished("后天下午 3 点开会。"), on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, "后天下午 3 点开会。")
        XCTAssertEqual(notice, .polished(originalText: "嗯，后天三点开会。", canSwap: true))

        // 场景 B：手改正文后重试成功，不覆盖用户文字，仅提供整理稿对照与复制
        coordinator.perform(action: .insertVoiceTranscript(failed), on: editor, markdown: binding)
        editor.textStorage.append(NSAttributedString(string: "（补充）"))
        coordinator.textViewDidChange(editor)
        let editedSnapshot = editor.attributedText.string
        coordinator.perform(action: .replaceVoiceTranscriptWithPolished("后天下午 3 点开会。"), on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, editedSnapshot)
        XCTAssertEqual(notice, .restored(polishedText: "后天下午 3 点开会。", canSwap: false))
    }

    @MainActor
    func testIdenticalTranscriptHidesNotice() {
        var boundText = ""
        let binding = Binding(get: { boundText }, set: { boundText = $0 })
        let coordinator = MarkdownTextView.Coordinator(
            text: binding, triggerContext: .constant(nil), selectedToken: .constant(nil)
        )
        let editor = UITextView()
        var notice: ThoughtVoiceNoticeMode?
        coordinator.onVoiceNoticeChange = { notice = $0 }
        // 先插入一条带原文对照的口述，确保提示条处于显示态
        coordinator.perform(
            action: .insertVoiceTranscript(VoiceTranscriptSubmission(text: "我有点犹豫。", originalToRestore: "嗯，我有点犹豫。")),
            on: editor,
            markdown: binding
        )
        XCTAssertNotNil(notice)
        // 再插入一条极短相同句：自动收起多余提示条
        let draft = VoiceTranscriptSubmission(text: "明天记得买咖啡。", originalToRestore: nil)
        coordinator.perform(action: .insertVoiceTranscript(draft), on: editor, markdown: binding)
        XCTAssertEqual(editor.attributedText.string, "我有点犹豫。明天记得买咖啡。")
        XCTAssertNil(notice)
    }

    func testInsertionTextKeepsTranscriptWhenContentIsEmpty() {
        let result = ThoughtVoiceTranscriptInsertion.makeInsertionText(
            transcript: "今天开始练习更诚实地表达想法",
            currentContent: "",
            selectedRange: NSRange(location: 0, length: 0)
        )

        XCTAssertEqual(result, "今天开始练习更诚实地表达想法")
    }

    func testInsertionTextKeepsTranscriptInsideSentence() {
        let result = ThoughtVoiceTranscriptInsertion.makeInsertionText(
            transcript: "更像是长期节奏问题",
            currentContent: "我以为只是拖延但其实需要拆开看",
            selectedRange: NSRange(location: 7, length: 0)
        )

        XCTAssertEqual(result, "更像是长期节奏问题")
    }

    func testInsertionTextTrimsOuterWhitespaceFromTranscript() {
        let result = ThoughtVoiceTranscriptInsertion.makeInsertionText(
            transcript: "  所以先记录下来\n",
            currentContent: "今天有个判断：",
            selectedRange: NSRange(location: 7, length: 0)
        )

        XCTAssertEqual(result, "所以先记录下来")
    }

    func testInsertionTextAddsParagraphBreaksForLongTranscript() {
        let result = ThoughtVoiceTranscriptInsertion.makeInsertionText(
            transcript: "我今天突然意识到自己不是不想做这件事，而是每次开始之前都会把目标想得太大，结果还没动手就已经觉得累了。所以后面我可能要把第一步拆得更小一点，先让自己进入状态，再考虑完整计划。这样至少不会一直停在准备阶段。",
            currentContent: "",
            selectedRange: NSRange(location: 0, length: 0)
        )

        XCTAssertEqual(
            result,
            """
            我今天突然意识到自己不是不想做这件事，而是每次开始之前都会把目标想得太大，结果还没动手就已经觉得累了。

            所以后面我可能要把第一步拆得更小一点，先让自己进入状态，再考虑完整计划。

            这样至少不会一直停在准备阶段。
            """
        )
    }

    func testInsertionTextKeepsShortTranscriptAsSingleParagraph() {
        let result = ThoughtVoiceTranscriptInsertion.makeInsertionText(
            transcript: "今天先记一个判断，问题不是拖延，而是入口太重。",
            currentContent: "",
            selectedRange: NSRange(location: 0, length: 0)
        )

        XCTAssertEqual(result, "今天先记一个判断，问题不是拖延，而是入口太重。")
    }
}
