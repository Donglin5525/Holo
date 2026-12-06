import XCTest
import SwiftUI
@testable import Holo

/// 五款意向在各种进度 / 休息态 / 细节档位下都能画出图（防越界、除零、NaN 导致的崩溃）
@MainActor
final class FocusArtRenderCostTests: XCTestCase {
    func testEveryThemeRendersAcrossStates() {
        for theme in FocusTheme.allCases {
            for progress in [0.0, 0.5, 1.0] {
                for isRest in [false, true] {
                    for detail in [1.0, 0.5] {
                        let view = FocusThemeArt(
                            theme: theme, progress: progress, isRest: isRest, time: 12.5,
                            elapsed: progress * 1500, totalMinutes: 25, viewport: .full, detail: detail
                        )
                        .frame(width: 300, height: 480)
                        let renderer = ImageRenderer(content: view)
                        XCTAssertNotNil(renderer.cgImage, "\(theme) p=\(progress) rest=\(isRest) detail=\(detail)")
                    }
                }
            }
        }
    }

    func testRingHandlesVeryLongAndVeryShortSessions() {
        for minutes in [1, 90, 180] {
            let view = FocusThemeArt(theme: .ring, progress: 0.99, time: 1, elapsed: Double(minutes) * 60 * 0.99, totalMinutes: minutes)
                .frame(width: 300, height: 480)
            XCTAssertNotNil(ImageRenderer(content: view).cgImage)
        }
    }
}
