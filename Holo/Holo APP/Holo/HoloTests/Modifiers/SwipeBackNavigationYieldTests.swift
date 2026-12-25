//
//  SwipeBackNavigationYieldTests.swift
//  HoloTests
//
//  测试 SwipeBackNavigationYield.shouldYield(for:ignoreNavigationStack:) 的真实 UIKit 响应链判定：
//  1. 不在导航栈内的独立视图不让位；
//  2. 在根栈内且无推入子页时不让位，有推入子页时让位给栈顶页；
//  3. ignoreNavigationStack=true 仅当本视图在栈顶控制器内时才接管，上方再推入更深页面时仍须让位。
//

import XCTest
#if canImport(UIKit)
import UIKit
@testable import Holo

@MainActor
final class SwipeBackNavigationYieldTests: XCTestCase {

    func testStandaloneViewDoesNotYield() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let rootVC = UIViewController()
        let childView = UIView(frame: CGRect(x: 0, y: 0, width: 20, height: 844))
        rootVC.view.addSubview(childView)
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        rootVC.loadViewIfNeeded()

        XCTAssertFalse(SwipeBackNavigationYield.shouldYield(for: childView, ignoreNavigationStack: false))
        XCTAssertFalse(SwipeBackNavigationYield.shouldYield(for: childView, ignoreNavigationStack: true))
    }

    func testRootViewControllerWithoutPushedChildDoesNotYield() {
        let (window, _, vcs, views) = makeNavigationStack(depth: 1)
        _ = (window, vcs)

        XCTAssertFalse(SwipeBackNavigationYield.shouldYield(for: views[0], ignoreNavigationStack: false))
        XCTAssertFalse(SwipeBackNavigationYield.shouldYield(for: views[0], ignoreNavigationStack: true))
    }

    func testRootViewControllerYieldsWhenChildPushed() {
        let (window, _, _, views) = makeNavigationStack(depth: 2)
        _ = window

        XCTAssertTrue(SwipeBackNavigationYield.shouldYield(for: views[0], ignoreNavigationStack: false))
    }

    func testTopPushedViewControllerWithIgnoreFlagDoesNotYield() {
        let (window, _, _, views) = makeNavigationStack(depth: 2)
        _ = window

        XCTAssertFalse(SwipeBackNavigationYield.shouldYield(for: views[1], ignoreNavigationStack: true))
        XCTAssertTrue(SwipeBackNavigationYield.shouldYield(for: views[1], ignoreNavigationStack: false))
    }

    func testNonTopPushedViewControllerWithIgnoreFlagYieldsToTop() {
        let (window, _, _, views) = makeNavigationStack(depth: 3)
        _ = window

        XCTAssertTrue(SwipeBackNavigationYield.shouldYield(for: views[1], ignoreNavigationStack: true))
        XCTAssertFalse(SwipeBackNavigationYield.shouldYield(for: views[2], ignoreNavigationStack: true))
    }

    // MARK: - Helpers

    private func makeNavigationStack(depth: Int) -> (
        UIWindow,
        UINavigationController,
        [UIViewController],
        [UIView]
    ) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        var vcs: [UIViewController] = []
        var views: [UIView] = []

        for _ in 0..<depth {
            let vc = UIViewController()
            vc.loadViewIfNeeded()
            let gestureView = UIView(frame: CGRect(x: 0, y: 0, width: 20, height: 844))
            vc.view.addSubview(gestureView)
            vcs.append(vc)
            views.append(gestureView)
        }

        let nav = UINavigationController()
        nav.setViewControllers(vcs, animated: false)
        window.rootViewController = nav
        window.makeKeyAndVisible()
        nav.view.layoutIfNeeded()

        return (window, nav, vcs, views)
    }
}
#endif
