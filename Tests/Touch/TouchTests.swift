import XCTest

/// Drives the editor with real touches in the simulator.
final class TouchTests: XCTestCase {
    struct Info: Decodable { var t: Double; var dur: Double; var names: String; var tracks: Int; var sel: String; var x: Double; var scale: Double; var exp: Double; var pps: Double; var main: [[Double]] }
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--uitest"]
        app.launch()
        if !timeline.waitForExistence(timeout: 120) { print("TOUCH stuck: " + app.debugDescription.replacingOccurrences(of: "\n", with: " / ")); XCTFail("the editor didn't open") }
        sleep(2)
    }

    private var timeline: XCUIElement { app.descendants(matching: .any)["Timeline"].firstMatch }
    private func info() -> Info {
        usleep(700_000)
        let s = timeline.value as? String ?? ""
        guard let i = try? JSONDecoder().decode(Info.self, from: Data(s.utf8)) else { XCTFail("no timeline info: \(s)"); return Info(t: 0, dur: 0, names: "", tracks: 0, sel: "", x: 0, scale: 0, exp: 0, pps: 1, main: []) }
        print("TOUCH \(name) \(s)")
        return i
    }
    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { timeline.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
    private func drag(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double, hold: Double = 0.02) {
        at(x, y).press(forDuration: hold, thenDragTo: at(x2, y2), withVelocity: 150, thenHoldForDuration: 0.4)
    }

    func testScrollSelectSplitUndo() {
        let a = info()
        drag(300, 12, 180, 12)
        let b = info()
        XCTAssertEqual(b.t, a.t + 120 / a.pps, accuracy: 0.6, "dragging the timeline moves the playhead")
        let c = b.main[0]
        at(c[0] + c[2] / 2, c[1] + c[3] / 2).tap()
        XCTAssertEqual(info().sel, "one")
        app.buttons["Split"].firstMatch.tap()
        XCTAssertEqual(info().main.count, 3)
        app.buttons["Undo"].tap()
        XCTAssertEqual(info().main.count, 2)
    }

    func testTrimBothEnds() {
        drag(300, 12, 180, 12)
        var i = info(), c = i.main[0]
        at(c[0] + c[2] - 40, c[1] + 25).tap()
        i = info(); c = i.main[0]
        let y = c[1] + c[3] / 2
        drag(c[0] + c[2] + 6, y, c[0] + c[2] - 54, y)
        let e = info()
        XCTAssertEqual(e.dur, i.dur - 60 / i.pps, accuracy: 0.3, "dragging the right handle shortens the clip")
        XCTAssertEqual(e.main.count, 2)
        c = e.main[0]
        drag(c[0] - 6, y, c[0] + 42, y)
        let s = info()
        XCTAssertEqual(s.dur, e.dur - 48 / e.pps, accuracy: 0.3, "dragging the left handle shortens the clip")
    }

    func testReorderAndLift() {
        drag(300, 12, 150, 12)
        var i = info(), c = i.main[0]
        let y = c[1] + c[3] / 2, d = i.main[1]
        drag(max(50, c[0] + 20), y, d[0] + d[2] * 0.85, y, hold: 0.6)
        i = info()
        XCTAssertEqual(i.names, "two,one", "long-press and drag swaps clips")
        c = i.main[1]
        drag(max(50, c[0] + 30), y, max(60, c[0] + 40), 14, hold: 0.6)
        i = info()
        XCTAssertEqual(i.tracks, 2, "dragging above the main track makes a layer")
        XCTAssertEqual(i.names, "two")
    }

    func testPreviewAndColour() {
        let c = info().main[0]
        at(c[0] + 60, c[1] + 25).tap()
        let v = app.descendants(matching: .any)["Preview"].firstMatch
        v.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: v.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)))
        let i = info()
        XCTAssertGreaterThan(i.x, 0.05, "dragging the picture moves the clip")
        let bar = app.buttons["Cut right"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        bar.press(forDuration: 0.02, thenDragTo: bar.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: 200, thenHoldForDuration: 0.3)
        app.buttons["Colour"].firstMatch.tap()
        app.buttons["Basic"].firstMatch.tap()
        sleep(1)
        let s = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Exposure'")).firstMatch
        XCTAssertTrue(s.waitForExistence(timeout: 5))
        s.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)).press(forDuration: 0.05, thenDragTo: s.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
        XCTAssertGreaterThan(info().exp, 0.1, "sliders respond to touch")
    }
}
