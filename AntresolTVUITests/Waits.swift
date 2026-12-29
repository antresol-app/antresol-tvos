import XCTest

/// Waits until the screen stops changing (a page has settled, its pictures are in), at most `timeout`
/// seconds: false when it never did (a video plays).
@discardableResult
func waitForStillScreen(timeout: TimeInterval = 5) -> Bool {
    let from = Date()
    var last = XCUIScreen.main.screenshot().pngRepresentation
    repeat {
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let now = XCUIScreen.main.screenshot().pngRepresentation
        if now == last { return true }
        last = now
    } while Date().timeIntervalSince(from) < timeout
    return false
}
