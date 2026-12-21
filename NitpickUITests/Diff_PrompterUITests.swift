//
//  Diff_PrompterUITests.swift
//  Diff PrompterUITests
//
//  Created by Adrian Price on 25/4/2026.
//

import XCTest

final class LaunchPerformanceTests: XCTestCase {

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
