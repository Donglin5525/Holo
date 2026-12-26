//
//  HorizontalGestureLockTests.swift
//  HoloTests
//
//  横向手势方向锁定测试
//

import XCTest
@testable import Holo

final class HorizontalGestureLockTests: XCTestCase {

    func testSmallMovementStaysUndecided() {
        var lock = HorizontalGestureLock()

        XCTAssertEqual(lock.update(translation: CGSize(width: 5, height: 4)), .undecided)
        XCTAssertEqual(lock.axis, .undecided)
    }

    func testHorizontalMovementLocksWhenClearlyDominant() {
        var lock = HorizontalGestureLock()

        XCTAssertEqual(lock.update(translation: CGSize(width: -12, height: 9)), .horizontal)
        XCTAssertEqual(lock.axis, .horizontal)
    }

    func testVerticalMovementLocksAndDoesNotFlipBackToHorizontal() {
        var lock = HorizontalGestureLock()

        XCTAssertEqual(lock.update(translation: CGSize(width: 7, height: 12)), .vertical)
        XCTAssertEqual(lock.update(translation: CGSize(width: 40, height: 13)), .vertical)
    }

    func testHorizontalMovementDoesNotFlipToVerticalAfterLocking() {
        var lock = HorizontalGestureLock()

        XCTAssertEqual(lock.update(translation: CGSize(width: -18, height: 4)), .horizontal)
        XCTAssertEqual(lock.update(translation: CGSize(width: -24, height: 28)), .horizontal)
    }

    func testDiagonalMovementWaitsForClearIntent() {
        var lock = HorizontalGestureLock()

        XCTAssertEqual(lock.update(translation: CGSize(width: 11, height: 10)), .undecided)
        XCTAssertEqual(lock.update(translation: CGSize(width: 18, height: 10)), .horizontal)
    }

    func testChartPanAcceptsClearlyHorizontalIntent() {
        XCTAssertTrue(
            ChartGestureArbitration.shouldBeginHorizontalPan(
                velocity: CGPoint(x: 180, y: 70)
            )
        )
    }

    func testChartPanYieldsVerticalAndAmbiguousIntentToScrollView() {
        XCTAssertFalse(
            ChartGestureArbitration.shouldBeginHorizontalPan(
                velocity: CGPoint(x: 40, y: 160)
            )
        )
        XCTAssertFalse(
            ChartGestureArbitration.shouldBeginHorizontalPan(
                velocity: CGPoint(x: 100, y: 95)
            )
        )
    }

    func testChartPanNeverRecognizesSimultaneouslyWithPageScroll() {
        XCTAssertFalse(ChartGestureArbitration.allowsSimultaneousRecognition)
    }

    func testAmountSortReturnsToTimelineWhenChartNavigatesByDate() {
        XCTAssertEqual(
            FinanceDetailSortOrder.amountDescending.orderForChartNavigation,
            .timeDescending
        )
        XCTAssertEqual(
            FinanceDetailSortOrder.amountAscending.orderForChartNavigation,
            .timeDescending
        )
        XCTAssertEqual(
            FinanceDetailSortOrder.timeAscending.orderForChartNavigation,
            .timeAscending
        )
    }

    func testFinanceDetailAmountSortUsesDateAsStableTieBreaker() {
        let older = FinanceDetailSortValue(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            date: Date(timeIntervalSince1970: 100),
            amount: 50
        )
        let newer = FinanceDetailSortValue(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            date: Date(timeIntervalSince1970: 200),
            amount: 50
        )

        XCTAssertTrue(
            FinanceDetailSortOrder.amountDescending.areInIncreasingOrder(newer, older)
        )
        XCTAssertTrue(
            FinanceDetailSortOrder.amountAscending.areInIncreasingOrder(newer, older)
        )
    }

    func testFinanceDetailTimeSortSupportsBothDirections() {
        let older = FinanceDetailSortValue(
            id: UUID(),
            date: Date(timeIntervalSince1970: 100),
            amount: 10
        )
        let newer = FinanceDetailSortValue(
            id: UUID(),
            date: Date(timeIntervalSince1970: 200),
            amount: 20
        )

        XCTAssertTrue(
            FinanceDetailSortOrder.timeDescending.areInIncreasingOrder(newer, older)
        )
        XCTAssertTrue(
            FinanceDetailSortOrder.timeAscending.areInIncreasingOrder(older, newer)
        )
    }

    // MARK: - DaySwipeContainer 豁免区与子手势锁

    func testDaySwipeExclusionPolicyExcludesLeftEdgeAndChartFrames() {
        let trendCard = CGRect(x: 16, y: 260, width: 358, height: 220)
        let timelineCard = CGRect(x: 16, y: 520, width: 358, height: 180)
        let frames = [trendCard, timelineCard, .zero]

        // 左缘 24pt 内让位给边缘返回
        XCTAssertTrue(
            DaySwipeExclusionPolicy.shouldExclude(
                startLocation: CGPoint(x: 12, y: 120),
                edgeExclusionWidth: 24,
                excludedFrames: frames
            )
        )
        // 趋势图卡片内起手应豁免切天
        XCTAssertTrue(
            DaySwipeExclusionPolicy.shouldExclude(
                startLocation: CGPoint(x: 180, y: 360),
                edgeExclusionWidth: 24,
                excludedFrames: frames
            )
        )
        // 睡眠时间轴卡片内起手应豁免切天
        XCTAssertTrue(
            DaySwipeExclusionPolicy.shouldExclude(
                startLocation: CGPoint(x: 220, y: 600),
                edgeExclusionWidth: 24,
                excludedFrames: frames
            )
        )
        // 顶部摘要卡片（非图表、非左缘）放行切天
        XCTAssertFalse(
            DaySwipeExclusionPolicy.shouldExclude(
                startLocation: CGPoint(x: 180, y: 120),
                edgeExclusionWidth: 24,
                excludedFrames: frames
            )
        )
        // 两张卡片之间的间隙放行切天
        XCTAssertFalse(
            DaySwipeExclusionPolicy.shouldExclude(
                startLocation: CGPoint(x: 180, y: 500),
                edgeExclusionWidth: 24,
                excludedFrames: frames
            )
        )
    }

    func testDaySwipeGestureStateChildGestureLockIsReferenceCountedAndClamped() {
        let state = DaySwipeGestureState()
        XCTAssertFalse(state.isChildGestureActive)

        state.beginChildGesture()
        XCTAssertTrue(state.isChildGestureActive)

        state.beginChildGesture()
        state.endChildGesture()
        XCTAssertTrue(state.isChildGestureActive)

        state.endChildGesture()
        XCTAssertFalse(state.isChildGestureActive)

        // 重复释放不会下溢成负数
        state.endChildGesture()
        XCTAssertFalse(state.isChildGestureActive)
    }

    func testDaySwipeDragSessionLocksHorizontalAndClearsOnChildGesture() {
        var session = DaySwipeDragSession()
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(session.isHorizontal)
        XCTAssertEqual(session.offset, 0)

        // 横向明显位移：锁定水平并产生 0.3x 跟手偏移
        session.update(
            startLocation: CGPoint(x: 180, y: 120),
            translation: CGSize(width: -100, height: 8),
            edgeExclusionWidth: 24,
            excludedFrames: [],
            isChildGestureActive: false
        )
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(session.isHorizontal)
        XCTAssertEqual(session.offset, -30, accuracy: 0.001)

        // 若中途子手势介入：立即让位并清零偏移
        session.update(
            startLocation: CGPoint(x: 180, y: 120),
            translation: CGSize(width: -140, height: 8),
            edgeExclusionWidth: 24,
            excludedFrames: [],
            isChildGestureActive: true
        )
        XCTAssertTrue(session.isExcluded)
        XCTAssertFalse(session.isHorizontal)
        XCTAssertEqual(session.offset, 0)
    }

    func testDaySwipeDragSessionYieldsVerticalAndExcludedRegion() {
        var verticalSession = DaySwipeDragSession()
        verticalSession.update(
            startLocation: CGPoint(x: 180, y: 120),
            translation: CGSize(width: 4, height: 30),
            edgeExclusionWidth: 24,
            excludedFrames: [],
            isChildGestureActive: false
        )
        XCTAssertTrue(verticalSession.isActive)
        XCTAssertFalse(verticalSession.isHorizontal)
        XCTAssertEqual(verticalSession.offset, 0)

        var edgeSession = DaySwipeDragSession()
        edgeSession.update(
            startLocation: CGPoint(x: 10, y: 120),
            translation: CGSize(width: 80, height: 4),
            edgeExclusionWidth: 24,
            excludedFrames: [],
            isChildGestureActive: false
        )
        XCTAssertTrue(edgeSession.isExcluded)
        XCTAssertFalse(edgeSession.isHorizontal)
        XCTAssertEqual(edgeSession.offset, 0)
    }

    func testDaySwipeDragTrackerConsumesAndResetsCleanly() {
        let tracker = DaySwipeDragTracker()
        var session = DaySwipeDragSession()
        session.update(
            startLocation: CGPoint(x: 200, y: 120),
            translation: CGSize(width: -90, height: 5),
            edgeExclusionWidth: 24,
            excludedFrames: [],
            isChildGestureActive: false
        )
        tracker.record(session)

        let consumed = tracker.consume()
        XCTAssertTrue(consumed.isHorizontal)
        XCTAssertEqual(consumed.offset, -27, accuracy: 0.001)

        // 消费后立即归零，避免重复触发
        let second = tracker.consume()
        XCTAssertFalse(second.isActive)
        XCTAssertFalse(second.isHorizontal)
        XCTAssertEqual(second.offset, 0)

        // 模拟被取消后 reset，也能彻底清空
        tracker.record(session)
        tracker.reset()
        let afterReset = tracker.consume()
        XCTAssertFalse(afterReset.isActive)
        XCTAssertEqual(afterReset.offset, 0)
    }

    // MARK: - 右滑返回拖拽会话（2026-12-22「今天」页整页停在半路回归）

    func testSwipeBackSessionTracksHorizontalDragAndEndsCleanly() {
        var session = SwipeBackDragSession()

        XCTAssertEqual(session.handle(.began), .none)
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(
            session.handle(.changed(CGSize(width: 60, height: 4))),
            .translate(60)
        )
        XCTAssertEqual(session.handle(.ended(900)), .dismiss(900))
        XCTAssertFalse(session.isActive)
    }

    func testSwipeBackSessionYieldsVerticalDragWithoutDismissing() {
        var session = SwipeBackDragSession()

        session.handle(.began)
        XCTAssertEqual(
            session.handle(.changed(CGSize(width: 5, height: 30))),
            .translate(0)
        )
        // 纵向滚动被系统接管后松手：只回弹，绝不关闭
        XCTAssertEqual(session.handle(.ended(1200)), .none)
        XCTAssertFalse(session.isActive)
    }

    func testSwipeBackSessionInterruptAlwaysResetsAndNeverDisplaces() {
        var session = SwipeBackDragSession()

        session.handle(.began)
        session.handle(.changed(CGSize(width: 140, height: 6)))
        XCTAssertTrue(session.isActive)

        // 手势层被拆除 / 系统取消 / 页面失活：会话归零
        session.interrupt()
        XCTAssertFalse(session.isActive)

        // 中断之后再来的任何事件都不产生位移、不关闭
        XCTAssertEqual(session.handle(.changed(CGSize(width: 220, height: 6))), .none)
        XCTAssertEqual(session.handle(.ended(2000)), .none)
    }

    func testSwipeBackSessionLateEventsAfterEndedDoNothing() {
        var session = SwipeBackDragSession()

        session.handle(.began)
        session.handle(.changed(CGSize(width: 30, height: 2)))
        session.handle(.ended(100))
        // 结束后才到的残留 changed / ended（乱序或重复投递）不得再次触发关闭
        XCTAssertEqual(session.handle(.changed(CGSize(width: 300, height: 2))), .none)
        XCTAssertEqual(session.handle(.ended(5000)), .none)
        XCTAssertFalse(session.isActive)
    }

    func testSwipeBackSessionRestartAfterInterruptLocksAnew() {
        var session = SwipeBackDragSession()

        session.handle(.began)
        session.handle(.changed(CGSize(width: 4, height: 40)))
        session.interrupt()

        session.handle(.began)
        XCTAssertEqual(
            session.handle(.changed(CGSize(width: 50, height: 3))),
            .translate(50)
        )
        XCTAssertEqual(session.handle(.ended(800)), .dismiss(800))
    }
}
