import XCTest

/// Drives the real app with real papers. Needs a network connection the first time, to fetch them.
@MainActor final class ReadingTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Most tests are about the printed page, which a phone doesn't open to.
    private func launch(reset: Bool = true, asText: Bool = false, _ extra: [String] = []) {
        app.launchArguments = (reset ? ["-reset"] : []) + ["-readsAsText", asText ? "YES" : "NO"] + extra
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    private func openPaper(_ title: String) {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        for _ in 0..<4 where !row.waitForExistence(timeout: 3) || !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(paper.waitForExistence(timeout: 60), "the PDF opens")
        sleep(1)
    }

    private var paper: XCUIElement { app.descendants(matching: .any)["paper"].firstMatch }
    private func citation(_ key: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Citation \(key)")).firstMatch }

    private func jump(to section: String) {
        app.buttons["Contents"].firstMatch.tap()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", section)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        for _ in 0..<6 where !entry.isHittable {
            // On an iPad the list is a popover, and touching anywhere else closes it.
            let x = isPad ? entry.frame.midX / app.frame.width : 0.5
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.2)))
            sleep(1)
        }
        entry.tap()
        sleep(1)
    }

    func testFollowCitationAndReturn() {
        launch()
        shot("library")
        openPaper("Dynamo")
        shot("reader")
        let tenth = citation("10")
        for _ in 0..<4 where !tenth.exists { paper.swipeUp(velocity: .slow); sleep(1) }
        XCTAssertTrue(tenth.exists, "citations are found in a PDF that has no links")
        jump(to: "Peer to Peer")
        shot("jumped")
        XCTAssertTrue(app.buttons["return"].exists)
        let chord = citation("20")
        for _ in 0..<5 where !chord.exists { paper.swipeUp(velocity: .slow); sleep(1) }
        chord.tap()
        let title = app.staticTexts["citation-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.localizedCaseInsensitiveContains("Chord"))
        XCTAssertTrue(app.staticTexts["Why it’s cited here"].exists)
        sleep(2)
        shot("citation")
        app.buttons["Read"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Chord"].waitForExistence(timeout: 10))
        XCTAssertTrue(paper.waitForExistence(timeout: 60))
        sleep(2)
        shot("followed")
        app.navigationBars["Chord"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Dynamo"].waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertTrue(chord.waitForExistence(timeout: 3), "back at the same place in the original paper")
        shot("returned")
    }

    func testHighlightNoteAndPosition() {
        launch()
        openPaper("Dynamo")
        select()
        app.menuItems["Highlight"].firstMatch.tap()
        sleep(1)
        shot("highlighted")
        app.buttons[isPad ? "Mark Up" : "More"].firstMatch.tap()
        app.buttons["New Note"].tap()
        let editor = app.textViews["note-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Availability is the product here.")
        app.buttons["Save"].tap()
        app.buttons["Margin"].firstMatch.tap()
        app.buttons["Notes"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Availability is the product here."].waitForExistence(timeout: 5))
        shot("notes")
        if isPad { app.buttons["Margin"].firstMatch.tap() } else { app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast) }
        sleep(1)
        jump(to: "Data Versioning")
        sleep(3)
        app.terminate()
        launch(reset: false)
        openPaper("Dynamo")
        XCTAssertTrue(app.staticTexts["Page 6 of 16"].waitForExistence(timeout: 5) || app.staticTexts["Page 7 of 16"].exists, "position survives a relaunch")
        shot("restored")
    }

    func testAskAboutPassage() throws {
        let port = UInt16.random(in: 20_000...40_000)
        let model = try StubModel(port: port)
        launch(["-ai.service", "custom", "-ai.models", "{custom = \"stub\";}", "-ai.urls", "{custom = \"http://127.0.0.1:\(port)/v1\";}"])
        openPaper("Dynamo")
        select()
        app.menuItems["Ask"].firstMatch.tap()
        let suggestion = app.buttons["Why did they design it this way?"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        shot("ask-open")
        suggestion.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'two versions are concurrent'")).firstMatch.waitForExistence(timeout: 15))
        let sent = try XCTUnwrap(model.requests.first)
        XCTAssertTrue(sent.contains("Consistent hashing") || sent.contains("consistent hashing"), "the paper itself is sent")
        XCTAssertTrue(sent.contains("About this passage"), "so is the selection")
        shot("answer")
        app.buttons["Save to Notes"].firstMatch.tap()
        let link = app.links.matching(NSPredicate(format: "label CONTAINS 'p. '")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), "the answer cites a page")
        link.tap()
        // SwiftUI reports a link inside a wrapped line slightly to the right of where it draws it on a narrow screen.
        if !app.buttons["return"].waitForExistence(timeout: 2) { link.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -38, dy: 10)).tap() }
        XCTAssertTrue(app.buttons["return"].waitForExistence(timeout: 5), "tapping it goes there and offers a way back")
        sleep(1)
        shot("grounded")
    }

    /// Selects a word on the page.
    private func select() {
        let ask = app.menuItems["Ask"].firstMatch
        for y in [0.45, 0.5, 0.55, 0.6] {
            paper.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y)).press(forDuration: 1.0)
            if ask.waitForExistence(timeout: 3) { shot("selection"); return }
        }
        shot("no-selection")
        XCTFail("the selection menu offers Ask")
    }

    private func chooseLayout(_ name: String) {
        app.buttons[isPad ? "Mark Up" : "More"].firstMatch.tap()
        app.buttons[name].firstMatch.tap()
        sleep(2)
    }

    func testReadsAsText() {
        launch(asText: true)
        openPaper("Dynamo")
        shot("text-start")
        XCTAssertTrue(app.textViews["paper"].exists, "a phone opens to text")
        select()
        app.menuItems["Highlight"].firstMatch.tap()
        sleep(1)
        shot("text-highlight")
        jump(to: "Peer to Peer")
        XCTAssertTrue(app.buttons["return"].exists)
        shot("text-jumped")
        let chord = app.links["[20]"].firstMatch
        for _ in 0..<5 where !(chord.exists && chord.isHittable) { paper.swipeUp(velocity: .slow); sleep(1) }
        chord.tap()
        let title = app.staticTexts["citation-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.localizedCaseInsensitiveContains("Chord"))
        shot("text-citation")
        if !isPad { app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast) } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap() }
        sleep(1)
        jump(to: "Data Versioning")
        shot("text-versioning")
        chooseLayout("Show Printed Page")
        shot("text-to-page")
        XCTAssertTrue(app.staticTexts["Data Versioning"].exists, "the page opens at the same place")
        chooseLayout("Read as Text")
        shot("page-to-text")
        XCTAssertTrue(app.staticTexts["Data Versioning"].exists, "and so does the text")
        app.terminate()
        launch(reset: false, asText: true)
        openPaper("Dynamo")
        shot("text-restored")
        XCTAssertTrue(app.staticTexts["Data Versioning"].exists, "position survives a relaunch")
    }

    func testTextFiguresAndMaths() {
        launch(asText: true, ["-theme", "dark"])
        openPaper("Attention")
        shot("maths-start")
        jump(to: "Scaled Dot-Product")
        shot("maths-equation")
        jump(to: "Encoder and Decoder")
        shot("maths-body")
        jump(to: "Model Architecture")
        paper.swipeUp(velocity: .slow)
        sleep(1)
        shot("maths-figure")
        for y in [0.3, 0.45, 0.6, 0.75] where !app.buttons["Ask About This"].waitForExistence(timeout: 1) {
            paper.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
        }
        XCTAssertTrue(app.buttons["Ask About This"].waitForExistence(timeout: 5))
        sleep(1)
        shot("figure")
        app.buttons["Ask About This"].tap()
        XCTAssertTrue(app.images["Selected region"].waitForExistence(timeout: 5), "the figure is attached as a picture")
        shot("figure-ask")
    }

    /// A paper that cites by author and year, with figures, sections and a reference list to follow.
    func testTextReferences() {
        launch(asText: true)
        app.buttons["Add Paper"].firstMatch.tap()
        let field = app.textFields["import-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("arxiv.org/abs/2106.09685\n")
        XCTAssertTrue(app.staticTexts["import-title"].waitForExistence(timeout: 20))
        app.buttons["Read Now"].tap()
        XCTAssertTrue(paper.waitForExistence(timeout: 90))
        sleep(2)

        func find(_ label: String) -> XCUIElement {
            // The same work can be cited many times. Take one on screen, clear of the bars.
            for _ in 0..<8 {
                let screen = app.frame.insetBy(dx: 0, dy: 130)
                if let link = app.links.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.first(where: { screen.contains($0.frame) }) { return link }
                paper.swipeUp(velocity: .slow); sleep(1)
            }
            XCTFail(label)
            return app.links[label].firstMatch
        }
        func close() {
            if isPad { app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap() } else { app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast) }
            sleep(1)
        }
        let title = app.staticTexts["citation-title"]
        jump(to: "Problem Statement")
        shot("refs-start")
        find("Vaswani et al., 2017").tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.localizedCaseInsensitiveContains("Attention"))
        shot("refs-author-year")
        close()

        jump(to: "Introduction")
        find("Section 3").tap()
        sleep(1)
        XCTAssertTrue(app.buttons["return"].exists)
        shot("refs-section")

        jump(to: "References")
        shot("refs-list")
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "an entry in the reference list opens")
        shot("refs-entry")
    }

    /// Tables are pictures, but what they cite can still be tapped.
    func testTextTableCitation() {
        launch(asText: true)
        openPaper("Attention")
        jump(to: "Machine Translation")
        app.links["Table 2"].firstMatch.tap()
        sleep(1)
        shot("table")
        // Placed for a phone, where the table fills the width.
        guard !isPad else { return }
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.265)).tap()
        XCTAssertTrue(app.buttons["Ask About This"].waitForExistence(timeout: 5), "the rest of the table opens to zoom")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.177, dy: 0.357)).tap()
        let title = app.staticTexts["citation-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.localizedCaseInsensitiveContains("Outrageously"), title.label)
        shot("table-citation")
    }

    func testImportByIdentifier() {
        launch()
        app.buttons["Add Paper"].firstMatch.tap()
        let field = app.textFields["import-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("arxiv.org/abs/1412.6980\n")
        let title = app.staticTexts["import-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertTrue(title.label.contains("Adam"))
        shot("found")
        app.buttons["Read Now"].tap()
        XCTAssertTrue(paper.waitForExistence(timeout: 60))
        sleep(2)
        shot("imported")
    }

    func testRegionInkAndZoom() {
        launch()
        openPaper("Dynamo")
        jump(to: "System Interface")
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6)).doubleTap()
        sleep(1)
        shot("column")
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6)).doubleTap()
        sleep(1)
        app.buttons[isPad ? "Mark Up" : "More"].firstMatch.tap()
        app.buttons["Ask About a Figure or Equation"].tap()
        sleep(1)
        let at = { (x: Double, y: Double) in self.app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        at(0.18, 0.4).press(forDuration: 0.1, thenDragTo: at(0.45, 0.65))
        XCTAssertTrue(app.images["Selected region"].waitForExistence(timeout: 5), "the region is attached as a picture")
        shot("region")
        if isPad { app.buttons["Margin"].firstMatch.tap() } else { app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast) }
        sleep(1)
        app.buttons[isPad ? "Mark Up" : "More"].firstMatch.tap()
        app.buttons["Draw with Pencil"].tap()
        sleep(2)
        at(0.2, 0.4).press(forDuration: 0.05, thenDragTo: at(0.4, 0.5))
        at(0.4, 0.4).press(forDuration: 0.05, thenDragTo: at(0.2, 0.5))
        sleep(1)
        shot("drawing")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)
        shot("drawn")
    }

    func testReferencesAndNotebook() {
        launch()
        openPaper("Dynamo")
        select()
        app.menuItems["Highlight"].firstMatch.tap()
        app.buttons["Margin"].firstMatch.tap()
        app.buttons["References"].firstMatch.tap()
        sleep(1)
        shot("references")
        let chord = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bigtable'")).firstMatch
        XCTAssertTrue(chord.waitForExistence(timeout: 5))
        chord.tap()
        sleep(2)
        shot("reference")
        if !isPad { app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); sleep(1) }
        app.buttons["Library"].firstMatch.tap()
        sleep(1)
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Notebook' AND (elementType == 9 OR elementType == 75)")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Page 1"].firstMatch.waitForExistence(timeout: 5) || app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Dynamo'")).firstMatch.exists)
        shot("notebook")
    }

    func testOpensDark() {
        launch(reset: true, ["-theme", "dark"])
        openPaper("Attention")
        shot("dark-start")
    }

    func testDiscoverAndThemes() {
        launch()
        // A tab bar button on a phone, a sidebar row on a wide iPad.
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Discover' AND (elementType == 9 OR elementType == 75)")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Storage at scale"].waitForExistence(timeout: 5))
        shot("discover")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Library' AND (elementType == 9 OR elementType == 75)")).firstMatch.tap()
        openPaper("Attention")
        for theme in ["Paper", "Dark", "Auto"] {
            if !isPad { app.buttons["More"].firstMatch.tap() }
            app.buttons["Reading Appearance"].firstMatch.tap()
            app.buttons[theme].firstMatch.tap()
            sleep(1)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.4)).tap()
            sleep(1)
            shot("theme-\(theme)")
        }
    }
}
