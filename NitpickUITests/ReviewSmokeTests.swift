import XCTest

final class ReviewSmokeTests: XCTestCase {
    @MainActor
    func testSaveNoteAndPreviewMarkdown() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["NITPICK_REVIEW_SMOKE"] = "1"
        // NSArgumentDomain overrides this preference only in the test process.
        app.launchArguments = ["-promptPreamble", "Please review."]
        app.launch()
        defer { app.terminate() }

        let elements = app.descendants(matching: .any)
        let line = elements.matching(NSPredicate(format: "label == %@", "New line 1, added, let count = 1")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15))
        line.click()
        let draft = elements["review.draft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        draft.click()
        draft.typeText("Use zero.")
        app.buttons["Save"].click()

        let review = app.buttons["review.open"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.click()
        let markdown = elements["review.markdown"]
        XCTAssertTrue(markdown.waitForExistence(timeout: 5))
        let actual = try XCTUnwrap(markdown.value as? String)

        // Only the note UUID changes between runs. Check its format and then
        // compare the entire prompt, including the selected line and newlines.
        let header = try XCTUnwrap(actual.range(of: "### Request [0-9A-F]{8}", options: .regularExpression))
        let expected = """
        Please review.

        Repository: Example
        Branch: main
        Files with feedback: 1 | Requests: 1

        # Uncommitted changes

        ## "Example.swift"

        \(actual[header]) · new line 1
        Use zero.

        Source excerpt (> marks selection)
        ```
        >+ let count = 1
        ```

        """
        XCTAssertEqual(actual, expected)
    }
}
