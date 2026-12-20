//
//  ChatInputUpgradeTests.swift
//  HoloTests
//
//  P0 手机端对话输入舱体验升级单测：
//  - 零步长按语音手势分区与计时格式
//  - 生成中消息排队入队/撤回顺序
//  - 用户气泡重新编辑态与已停止/失败消息重试用户原话解析
//

import Combine
import XCTest
@testable import Holo

@MainActor
final class ChatInputUpgradeTests: XCTestCase {

    // MARK: - P0-1 长按语音手势判定

    func testHoldToSpeakZoneDefaultAndSmallJitter() {
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: .zero), .send)
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: -20, height: -18)), .send)
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: 30, height: 12)), .send)
    }

    func testHoldToSpeakZoneCancelAndEditThresholds() {
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: 0, height: -44)), .cancel)
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: 10, height: -80)), .cancel)
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: 44, height: 0)), .editText)
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: 72, height: -20)), .editText)
        // 向左滑不再误触转文字（避开左边缘系统返回冲突）
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: -60, height: 0)), .send)
        // 上滑取消优先级高于右滑，防止误发
        XCTAssertEqual(HoldToSpeakGestureEvaluator.resolveZone(translation: CGSize(width: 60, height: -50)), .cancel)
    }

    func testHoldToSpeakDurationFormatting() {
        XCTAssertEqual(HoldToSpeakGestureEvaluator.formattedDuration(-1), "0:00")
        XCTAssertEqual(HoldToSpeakGestureEvaluator.formattedDuration(0), "0:00")
        XCTAssertEqual(HoldToSpeakGestureEvaluator.formattedDuration(4.8), "0:04")
        XCTAssertEqual(HoldToSpeakGestureEvaluator.formattedDuration(65.2), "1:05")
    }

    // MARK: - P0-2 生成中排队发送与撤回

    func testEnqueueDuringStreamingPreservesFIFOAndClearsInput() async {
        let vm = ChatViewModel()
        vm.isStreaming = true
        vm.inputText = "  顺便查下本月餐饮还剩多少  "

        await vm.enqueueOrSendMessage()

        XCTAssertEqual(vm.pendingQueue, ["顺便查下本月餐饮还剩多少"])
        XCTAssertEqual(vm.nextQueuedMessage, "顺便查下本月餐饮还剩多少")
        XCTAssertEqual(vm.inputText, "")

        vm.inputText = "再对比一下上周"
        await vm.enqueueOrSendMessage()
        XCTAssertEqual(vm.pendingQueue, ["顺便查下本月餐饮还剩多少", "再对比一下上周"])

        // 空白不入队
        vm.inputText = "   \n  "
        await vm.enqueueOrSendMessage()
        XCTAssertEqual(vm.pendingQueue.count, 2)

        // 撤回队首
        vm.removeQueuedMessage(at: 0)
        XCTAssertEqual(vm.pendingQueue, ["再对比一下上周"])
    }

    // MARK: - P0-3 重新编辑与已停止消息重试解析

    func testBeginAndCancelEditingUserMessage() async {
        let vm = ChatViewModel()
        vm.inputText = ""
        let initialNonce = vm.inputFocusRequestNonce
        let userMsg = makeMessage(role: "user", content: "午饭 350，不对是 35")
        let aiMsg = makeMessage(role: "assistant", content: "已记录 ¥350")

        // 非用户消息不触发编辑态
        vm.beginEditingUserMessage(aiMsg)
        XCTAssertNil(vm.editingMessageId)
        XCTAssertEqual(vm.inputText, "")

        // 用户消息正确回填并触发聚焦信号
        vm.beginEditingUserMessage(userMsg)
        XCTAssertEqual(vm.editingMessageId, userMsg.id)
        XCTAssertEqual(vm.inputText, "午饭 350，不对是 35")
        XCTAssertEqual(vm.inputFocusRequestNonce, initialNonce + 1)

        // 取消编辑清空状态
        vm.cancelEditingUserMessage()
        XCTAssertNil(vm.editingMessageId)
        XCTAssertEqual(vm.inputText, "")
    }

    func testResolveUserMessageForRetryPrefersParentAndFallsBackToPreviousUser() async {
        let vm = ChatViewModel()
        let u1 = makeMessage(role: "user", content: "第一句")
        let a1 = makeMessage(role: "assistant", content: "已停止生成", parentId: u1.id, messageType: .userCancelled)
        let u2 = makeMessage(role: "user", content: "第二句")
        let a2 = makeMessage(role: "assistant", content: "已停止生成", parentId: nil, messageType: .userCancelled)
        vm.messages = [u1, a1, u2, a2]

        XCTAssertEqual(vm.resolveUserMessageForRetry(of: a1)?.id, u1.id)
        XCTAssertEqual(vm.resolveUserMessageForRetry(of: a2)?.id, u2.id)
    }

    // MARK: - P1-4 @ 引用生活对象解析与锚点管理

    func testMentionQueryParserActiveAndRemoval() {
        XCTAssertNil(ChatMentionQueryParser.activeQuery(in: "午饭 35"))
        XCTAssertEqual(ChatMentionQueryParser.activeQuery(in: "帮我看看 @"), "")
        XCTAssertEqual(ChatMentionQueryParser.activeQuery(in: "同步一下 @餐饮"), "餐饮")
        XCTAssertNil(ChatMentionQueryParser.activeQuery(in: "@餐饮 已经完成"))

        XCTAssertEqual(
            ChatMentionQueryParser.removingTrailingMentionTrigger(from: "同步一下 @餐饮"),
            "同步一下 "
        )
    }

    func testMentionMessageComposition() {
        let m1 = ChatMentionCandidate(id: "t1", kind: .task, title: "周五产品评审", subtitle: "明天", entityId: nil)
        let m2 = ChatMentionCandidate(id: "b1", kind: .budget, title: "餐饮预算", subtitle: "额度 ¥2400", entityId: nil)

        let composed = ChatMentionQueryParser.composeMessage(body: "帮我对齐一下", mentions: [m1, m2])
        XCTAssertTrue(composed.contains("任务「周五产品评审」"))
        XCTAssertTrue(composed.contains("预算「餐饮预算」"))
        XCTAssertTrue(composed.hasSuffix("帮我对齐一下"))

        let bodyOnlyEmpty = ChatMentionQueryParser.composeMessage(body: "   ", mentions: [m1])
        XCTAssertTrue(bodyOnlyEmpty.contains("任务「周五产品评审」"))
    }

    func testMentionBalancedSelectionCoversFourKinds() {
        let pool = [
            ChatMentionCandidate(id: "t1", kind: .task, title: "任务1", subtitle: "", entityId: nil),
            ChatMentionCandidate(id: "t2", kind: .task, title: "任务2", subtitle: "", entityId: nil),
            ChatMentionCandidate(id: "g1", kind: .goal, title: "目标1", subtitle: "", entityId: nil),
            ChatMentionCandidate(id: "b1", kind: .budget, title: "预算1", subtitle: "", entityId: nil),
            ChatMentionCandidate(id: "h1", kind: .thought, title: "想法1", subtitle: "", entityId: nil),
        ]
        let picked = ChatMentionCandidateService.balancedSelection(from: pool, limit: 4)
        XCTAssertEqual(picked.map(\.kind), [.task, .goal, .budget, .thought])
    }

    func testSelectAndRemoveMentionsRespectsLimitAndDeduplication() async {
        let vm = ChatViewModel()
        let m1 = ChatMentionCandidate(id: "1", kind: .task, title: "A", subtitle: "", entityId: nil)
        let m2 = ChatMentionCandidate(id: "2", kind: .goal, title: "B", subtitle: "", entityId: nil)
        let m3 = ChatMentionCandidate(id: "3", kind: .budget, title: "C", subtitle: "", entityId: nil)
        let m4 = ChatMentionCandidate(id: "4", kind: .thought, title: "D", subtitle: "", entityId: nil)

        vm.inputText = "查看 @A"
        vm.selectMentionCandidate(m1)
        XCTAssertEqual(vm.inputText, "查看 ")
        vm.selectMentionCandidate(m1) // 去重
        XCTAssertEqual(vm.selectedMentions.count, 1)

        vm.selectMentionCandidate(m2)
        vm.selectMentionCandidate(m3)
        vm.selectMentionCandidate(m4) // 超过 3 个淘汰最旧
        XCTAssertEqual(vm.selectedMentions.map(\.id), ["2", "3", "4"])

        vm.removeMentionCandidate(m3)
        XCTAssertEqual(vm.selectedMentions.map(\.id), ["2", "4"])
    }

    // MARK: - P1-5 图片缩略图挂入与上限

    func testPendingImageAttachmentsLimitAndRemoval() async {
        let vm = ChatViewModel()
        vm.attachImageData(Data([0x01]))
        vm.attachImageData(Data([0x02]))
        vm.attachImageData(Data([0x03]))
        vm.attachImageData(Data([0x04])) // 第 4 张被上限 3 拦截
        XCTAssertEqual(vm.pendingAttachments.count, 3)

        let removeId = vm.pendingAttachments[1].id
        vm.removePendingAttachment(id: removeId)
        XCTAssertEqual(vm.pendingAttachments.count, 2)
        XCTAssertFalse(vm.pendingAttachments.contains(where: { $0.id == removeId }))
    }

    // MARK: - P1-6 动态上下文轻追问建议

    func testFollowUpSuggesterByContextAndLength() {
        let financeReply = makeMessage(role: "assistant", content: "本周餐饮共 9 笔，合计支出 ¥412.50。")
        let financeChips = ChatFollowUpSuggester.suggestions(for: financeReply)
        XCTAssertFalse(financeChips.isEmpty)
        XCTAssertLessThanOrEqual(financeChips.count, 3)
        XCTAssertTrue(financeChips.allSatisfy { $0.count <= 10 })

        let taskReply = makeMessage(role: "assistant", content: "今天还有 3 项未完成任务需要处理。")
        let taskChips = ChatFollowUpSuggester.suggestions(for: taskReply)
        XCTAssertFalse(taskChips.isEmpty)
        XCTAssertTrue(taskChips.allSatisfy { $0.count <= 10 })

        let cancelledReply = makeMessage(role: "assistant", content: "已停止生成", messageType: .userCancelled)
        XCTAssertTrue(ChatFollowUpSuggester.suggestions(for: cancelledReply).isEmpty)

        // 未接入/查无数据/正在反问用户补细节时，绝不硬弹不相关追问
        let unavailableSleepReply = makeMessage(
            role: "assistant",
            content: "东林，我查了一下，目前系统还没有接入睡眠数据的详细记录功能，所以我没法直接告诉你最近的睡眠时长。"
        )
        XCTAssertTrue(ChatFollowUpSuggester.suggestions(for: unavailableSleepReply).isEmpty)

        let clarificationReply = makeMessage(
            role: "assistant",
            content: "好的，不过你还没告诉我具体的金额是多少呢？你想把每周餐饮预算定在多少？"
        )
        XCTAssertTrue(ChatFollowUpSuggester.suggestions(for: clarificationReply).isEmpty)

        // 真实有睡眠数据时，返回健康追问而非打卡追问
        let realSleepReply = makeMessage(role: "assistant", content: "你近 7 天平均睡眠 7 小时 12 分，整体比上周稳定。")
        let sleepChips = ChatFollowUpSuggester.suggestions(for: realSleepReply)
        XCTAssertFalse(sleepChips.isEmpty)
        XCTAssertFalse(sleepChips.contains("看本周打卡率"))
    }

    func testFollowUpOnlyAppearsForFreshSessionReply() async {
        let vm = ChatViewModel()
        vm.inputText = ""
        let oldBudgetReply = makeMessage(role: "assistant", content: "本月餐饮预算已使用 82%。")
        vm.messages = [oldBudgetReply]

        // 冷启动历史旧消息：freshFollowUpTargetMessageId 为 nil，绝不翻旧账弹追问
        XCTAssertTrue(vm.activeFollowUpSuggestions.isEmpty)

        // 只有本次会话新生成的 AI 回复才触发追问
        vm.freshFollowUpTargetMessageId = oldBudgetReply.id
        XCTAssertFalse(vm.activeFollowUpSuggestions.isEmpty)

        // 用户开始打字立刻自动收起
        vm.inputText = "帮我"
        XCTAssertTrue(vm.activeFollowUpSuggestions.isEmpty)
    }

    // MARK: - P2-1 草稿自动保存与恢复

    func testDraftStoreSaveLoadAndClear() {
        let suiteName = "holo.tests.chatDraft.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(ChatInputDraftStore.load(defaults: defaults), "")
        ChatInputDraftStore.save("下周去北京出差记得带充电器", defaults: defaults)
        XCTAssertEqual(ChatInputDraftStore.load(defaults: defaults), "下周去北京出差记得带充电器")

        // 纯空白不存草稿，并自动清空
        ChatInputDraftStore.save("   \n  ", defaults: defaults)
        XCTAssertEqual(ChatInputDraftStore.load(defaults: defaults), "")

        ChatInputDraftStore.save("第二条草稿", defaults: defaults)
        ChatInputDraftStore.clear(defaults: defaults)
        XCTAssertEqual(ChatInputDraftStore.load(defaults: defaults), "")
    }

    func testDraftRestoreAndEditIsolation() async {
        let suiteName = "holo.tests.chatDraftVM.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = ChatViewModel()
        vm.inputText = ""
        vm.persistInputDraft("切到记账页前写了一半的话", defaults: defaults)
        XCTAssertEqual(ChatInputDraftStore.load(defaults: defaults), "切到记账页前写了一半的话")

        // 重新编辑旧消息时，不能把正常草稿覆盖掉
        let oldUserMsg = makeMessage(role: "user", content: "原消息")
        vm.beginEditingUserMessage(oldUserMsg)
        vm.persistInputDraft("正在改旧消息", defaults: defaults)
        XCTAssertEqual(ChatInputDraftStore.load(defaults: defaults), "切到记账页前写了一半的话")

        // 退出编辑后清空输入框再恢复草稿，应还原回正常草稿
        vm.cancelEditingUserMessage()
        vm.restoreInputDraftIfNeeded(defaults: defaults)
        XCTAssertEqual(vm.inputText, "切到记账页前写了一半的话")
    }

    // MARK: - P2-3 长文本一键全屏编辑触发阈值

    func testLongTextExpandPolicyThresholds() {
        XCTAssertFalse(ChatInputLongTextPolicy.shouldShowExpandButton(for: ""))
        XCTAssertFalse(ChatInputLongTextPolicy.shouldShowExpandButton(for: "   \n\n\n\n  "))
        XCTAssertFalse(ChatInputLongTextPolicy.shouldShowExpandButton(for: "今天午饭花了 45 元"))
        XCTAssertFalse(ChatInputLongTextPolicy.shouldShowExpandButton(for: "第一行\n第二行\n第三行"))

        // 达到 4 行触发
        XCTAssertTrue(ChatInputLongTextPolicy.shouldShowExpandButton(for: "第一行\n第二行\n第三行\n第四行"))
        // 达到 80 字触发
        XCTAssertTrue(ChatInputLongTextPolicy.shouldShowExpandButton(for: String(repeating: "记", count: 80)))
    }

    // MARK: - 2026-12-20 性能与交互体验根治回归

    func testComposerStoreIsolationDoesNotTriggerViewModelObjectWillChange() async {
        let vm = ChatViewModel()
        var changeCount = 0
        let cancellable = vm.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { cancellable.cancel() }

        vm.inputText = "你好，测试逐字输入不触发整页重绘"
        vm.inputText = "你好，测试逐字输入不触发整页重绘 @预算"
        vm.attachImageData(Data([0x01, 0x02, 0x03]))
        vm.selectMentionCandidate(ChatMentionCandidate(id: "m1", kind: .budget, title: "餐饮预算", subtitle: "", entityId: nil))
        vm.inputText = ""

        XCTAssertEqual(changeCount, 0, "输入草稿/挂图/@ 锚点变动不应触发 ChatViewModel.objectWillChange")
    }

    func testMentionQueryParserIgnoresEmailAddresses() {
        XCTAssertNil(ChatMentionQueryParser.activeQuery(in: "test@gmail.com"))
        XCTAssertNil(ChatMentionQueryParser.activeQuery(in: "发给 a.b_c@foo.io"))
        XCTAssertNil(ChatMentionQueryParser.activeQuery(in: "user+tag@example.org"))
        XCTAssertEqual(ChatMentionQueryParser.removingTrailingMentionTrigger(from: "发给 test@gmail.com"), "发给 test@gmail.com")

        XCTAssertEqual(ChatMentionQueryParser.activeQuery(in: "@预算"), "预算")
        XCTAssertEqual(ChatMentionQueryParser.activeQuery(in: "帮我看看 @预算"), "预算")
        XCTAssertEqual(ChatMentionQueryParser.activeQuery(in: "看看@预算"), "预算")
    }

    func testEnqueueImageDuringStreamingQueuesCleanly() async {
        let vm = ChatViewModel()
        vm.isStreaming = true
        vm.inputText = "午饭小票"
        vm.attachImageData(Data([0xFF, 0xD8, 0xFF]))

        await vm.enqueueOrSendMessage()

        XCTAssertTrue(vm.pendingAttachments.isEmpty)
        XCTAssertEqual(vm.pendingImageQueue.count, 1)
        XCTAssertEqual(vm.totalQueuedCount, 1)
        XCTAssertEqual(vm.nextQueuedMessage, "[图片] 午饭小票")

        vm.removeQueuedMessage(at: 0)
        XCTAssertEqual(vm.totalQueuedCount, 0)
        XCTAssertNil(vm.nextQueuedMessage)
    }

    func testStreamingTextSplitKeepsStablePrefixAndActiveTail() {
        let single = AIReadableResponseView.splitStreamingText("只有一段正在吐字的内容")
        XCTAssertEqual(single.stablePrefix, "")
        XCTAssertEqual(single.activeTail, "只有一段正在吐字的内容")

        let multi = AIReadableResponseView.splitStreamingText("第一段结论\n\n第二段要点\n\n正在吐字")
        XCTAssertEqual(multi.stablePrefix, "第一段结论\n\n第二段要点")
        XCTAssertEqual(multi.activeTail, "正在吐字")
    }

    private func makeMessage(
        role: String,
        content: String,
        parentId: UUID? = nil,
        messageType: ChatMessageType = .normal
    ) -> ChatMessageViewData {
        ChatMessageViewData(
            id: UUID(),
            role: role,
            content: content,
            timestamp: Date(),
            intent: nil,
            extractedDataJSON: nil,
            isStreaming: false,
            parentMessageId: parentId,
            messageType: messageType
        )
    }
}
