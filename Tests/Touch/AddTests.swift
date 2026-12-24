import XCTest

/// The very first thing anyone does: new project, Add, pick something.
final class AddTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
        let shape = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '9:16'")).firstMatch
        XCTAssertTrue(shape.waitForExistence(timeout: 60)); shape.tap()
        XCTAssertTrue(app.buttons["Add"].firstMatch.waitForExistence(timeout: 30))
        sleep(2)
    }
    private func see(_ what: String, _ e: XCUIElement) -> Bool {
        let ok = e.waitForExistence(timeout: 25)
        print("TOUCH \(name) \(what): \(ok ? "yes" : "NO") hittable \(ok && e.isHittable)")
        if !ok { print("TOUCH stuck: " + app.debugDescription.replacingOccurrences(of: "\n", with: " / ")) }
        XCTAssertTrue(ok, what)
        return ok
    }
    private var photos: XCUIElement { app.buttons["Photos & videos"].firstMatch }
    private func pickerOpen() -> XCUIElement { app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Albums', 'Collections', 'Photos'}")).firstMatch }

    func testAddOpensPhotos() {
        let add = app.buttons["Add"].firstMatch
        print("TOUCH add frame \(add.frame) hittable \(add.isHittable) screen \(app.frame)")
        add.tap()
        guard see("Add menu opens", photos) else { return }
        photos.tap()
        guard see("photo picker opens", pickerOpen()) else { return }
        sleep(4)
        let pic = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo' OR label BEGINSWITH 'Video'")).firstMatch
        guard see("a photo is listed", pic) else { return }
        pic.tap(); sleep(1)
        app.buttons.matching(identifier: "Add").allElementsBoundByIndex.last { $0.isHittable }?.tap()
        _ = see("clip is on the timeline", app.buttons["Delete"].firstMatch.exists ? app.buttons["Delete"].firstMatch : app.buttons["EXPORT"].firstMatch)
        sleep(4)
        let export = app.buttons["EXPORT"].firstMatch
        print("TOUCH export enabled \(export.isEnabled)")
        XCTAssertTrue(export.isEnabled, "the photo was imported")
    }
    func testAddOpensFiles() {
        app.buttons["Add"].firstMatch.tap()
        let files = app.buttons["Files"].firstMatch
        guard see("Files listed", files) else { return }
        files.tap()
        _ = see("file picker opens", app.navigationBars.firstMatch)
    }
    func testCentrePlus() {
        app.descendants(matching: .any)["Preview"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = see("tapping the middle opens the Add menu", photos)
    }
}
