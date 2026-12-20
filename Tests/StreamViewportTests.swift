import Foundation
import Dispatch

@main
struct StreamViewportTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ name: String) {
            precondition(value, name)
            checks += 1
        }
        let portrait = CGRect(x: 0, y: 0, width: 800, height: 1100)
        let fold = CGRect(x: 0, y: 540, width: 800, height: 20)
        let top = CGRect(x: 0, y: 0, width: 800, height: 540)
        check(StreamViewport.frame(in: portrait, partiallyOpen: true, folds: [fold]) == top, "tabletop uses upper panel")
        check(StreamViewport.frame(in: portrait, partiallyOpen: false, folds: [fold]) == portrait, "unfolding restores full bounds even with stale division geometry")
        check(StreamViewport.frame(in: portrait, partiallyOpen: true, folds: []) == portrait, "posture before geometry remains full bounds")
        let landscape = CGRect(x: 0, y: 0, width: 1100, height: 800)
        let vertical = CGRect(x: 540, y: 0, width: 20, height: 800)
        check(StreamViewport.frame(in: landscape, partiallyOpen: true, folds: [vertical]) == CGRect(x: 0, y: 0, width: 540, height: 800), "book video stays on the left side of the fold")
        let wideFold = CGRect(x: 0, y: 390, width: 1100, height: 20)
        check(StreamViewport.frame(in: landscape, partiallyOpen: true, folds: [wideFold]).height == 390, "horizontal folds do not depend on portrait aspect ratio")
        let offset = CGRect(x: 20, y: 30, width: 800, height: 1100)
        check(StreamViewport.frame(in: offset, partiallyOpen: true, folds: [fold.offsetBy(dx: 20, dy: 30)]) == top.offsetBy(dx: 20, dy: 30), "nonzero bounds origin")
        for invalid in [CGRect.null, .infinite, .zero,
                        CGRect(x: 0, y: -20, width: 800, height: 10),
                        CGRect(x: 0, y: 1090, width: 800, height: 20),
                        CGRect(x: 0, y: 0, width: 800, height: 10),
                        CGRect(x: 10, y: 400, width: 700, height: 20),
                        CGRect(x: 0, y: 400, width: 800, height: 0)] {
            check(StreamViewport.frame(in: portrait, partiallyOpen: true, folds: [invalid]) == portrait, "invalid or partial obstruction must not shrink stream")
        }
        let earlier = fold.offsetBy(dx: 0, dy: -100)
        check(StreamViewport.frame(in: portrait, partiallyOpen: true, folds: [fold, earlier]).height == 440, "nearest upper obstruction wins")
        check(StreamViewport.frame(in: portrait, partiallyOpen: true, folds: [earlier, fold]).height == 440, "region order does not change viewport")
        check(StreamViewport.frame(in: .zero, partiallyOpen: true, folds: [fold]) == .zero, "zero layout is safe")
        for height in [100.0, 300, 500, 700, 900] {
            let moving = CGRect(x: 0, y: height, width: 800, height: 20)
            check(StreamViewport.frame(in: portrait, partiallyOpen: true, folds: [moving]).height == height, "geometry tracks every fold update without a posture transition")
        }
        check(StreamViewport.pixelSize(top.size, scale: 3) == CGSize(width: 2400, height: 1620), "client resolution follows actual upper viewport")
        check(StreamViewport.pixelSize(CGSize(width: 10.2, height: 20.8), scale: 2) == CGSize(width: 20, height: 42), "fractional pixel rounding")
        for size in [CGSize.zero, CGSize(width: -1, height: 2), CGSize(width: CGFloat.nan, height: 20), CGSize(width: CGFloat.infinity, height: 20)] {
            check(StreamViewport.pixelSize(size, scale: 2) == nil, "invalid size cannot reach Int conversion")
        }
        for scale in [CGFloat.zero, -1, .nan, .infinity, .greatestFiniteMagnitude] {
            check(StreamViewport.pixelSize(top.size, scale: scale) == nil, "invalid or overflowing scale rejected")
        }
        check(StreamViewport.needsResolutionUpdate(top.size, current: portrait.size), "height-only viewport changes request new resolution")
        check(!StreamViewport.needsResolutionUpdate(top.size, current: top.size), "stable resolution does not renegotiate")
        let tabletop = StreamViewport.layout(in: portrait, partiallyOpen: true, folds: [fold], occlusions: [])
        check(tabletop.videoFrame == top, "video ends above the hinge")
        check(tabletop.trackpadFrame == CGRect(x: 0, y: 560, width: 800, height: 540), "trackpad starts below the hinge")
        check(tabletop.posture == .tabletop, "horizontal division selects tabletop keyboard behavior")
        let book = StreamViewport.layout(in: landscape, partiallyOpen: true, folds: [vertical])
        check(book.posture == .book, "vertical division selects book controls")
        check(book.trackpadFrame == CGRect(x: 560, y: 0, width: 540, height: 800), "book gives the right panel to the trackpad")
        check(StreamViewport.layout(in: landscape, partiallyOpen: false, folds: [vertical]).videoFrame == landscape,
              "opening a book restores the full desktop")
        let outer = CGRect(x: 0, y: 0, width: 440, height: 920)
        check(StreamViewport.layout(in: outer, partiallyOpen: true, folds: []).videoFrame == outer,
              "tent and closed outer displays use the whole available window")
        let split = CGRect(x: 0, y: 0, width: 320, height: 420)
        check(StreamViewport.layout(in: split, partiallyOpen: true, folds: [vertical]).videoFrame == split,
              "a split window contained on one panel does not inherit a remote fold")
        var keyboard = PostureKeyboardPolicy()
        check(keyboard.update(posture: .tabletop, focused: false, hardwareKeyboard: false, keyboardVisible: false) == nil,
              "inactive desktops cannot open a keyboard")
        check(keyboard.update(posture: .tabletop, focused: true, hardwareKeyboard: false, keyboardVisible: false) == true,
              "entering tabletop opens the keyboard after focus is available")
        check(keyboard.update(posture: .tabletop, focused: true, hardwareKeyboard: false, keyboardVisible: false) == nil,
              "a pending automatic keyboard is requested once")
        keyboard.userRequestedVisibility(false)
        check(keyboard.update(posture: .tabletop, focused: true, hardwareKeyboard: false, keyboardVisible: false) == nil,
              "dismissal stays respected through fold geometry changes")
        _ = keyboard.update(posture: .flat, focused: true, hardwareKeyboard: false, keyboardVisible: false)
        check(keyboard.update(posture: .tabletop, focused: true, hardwareKeyboard: true, keyboardVisible: false) == nil,
              "hardware keyboard users retain the lower trackpad")
        check(keyboard.update(posture: .tabletop, focused: true, hardwareKeyboard: false, keyboardVisible: false) == true,
              "detaching the hardware keyboard enables tabletop typing")
        check(keyboard.update(posture: .tabletop, focused: true, hardwareKeyboard: true, keyboardVisible: true) == false,
              "attaching a hardware keyboard recovers the tabletop trackpad")
        check(keyboard.update(posture: .tabletop, focused: true, hardwareKeyboard: false, keyboardVisible: false) == true,
              "removing a hardware keyboard restores automatic typing")
        check(keyboard.update(posture: .book, focused: true, hardwareKeyboard: false, keyboardVisible: true) == false,
              "turning to book mode dismisses the automatic keyboard")
        keyboard.userRequestedVisibility(true)
        check(keyboard.update(posture: .flat, focused: true, hardwareKeyboard: false, keyboardVisible: true) == nil,
              "manual keyboard requests survive a posture change")
        let flat = StreamViewport.layout(in: portrait, partiallyOpen: false, folds: [fold], occlusions: [])
        check(flat.trackpadFrame == nil && flat.videoFrame == portrait, "opening restores the full touch surface")
        let camera = CGRect(x: 770, y: 50, width: 30, height: 42)
        let lowerCamera = CGRect(x: 0, y: 1010, width: 35, height: 35)
        let masked = StreamViewport.layout(in: portrait, partiallyOpen: true, folds: [fold],
                                           occlusions: [camera, lowerCamera])
        check(masked.videoFrame == CGRect(x: 0, y: 0, width: 770, height: 540), "camera avoids desktop controls")
        check(masked.trackpadFrame == CGRect(x: 35, y: 560, width: 765, height: 540), "lower camera trims trackpad only")
        let inverted = StreamViewport.layout(in: portrait, partiallyOpen: true, folds: [fold],
                                             occlusions: [lowerCamera, camera])
        check(masked == inverted, "separate panel occlusions are order independent")
        let left = CGRect(x: 0, y: 0, width: 40, height: 100)
        let shifted = StreamViewport.layout(in: portrait, partiallyOpen: false, folds: [], occlusions: [left])
        check(shifted.videoFrame.minX == 40 && shifted.videoFrame.maxX == 800, "left obstruction shifts the video origin")
        let obscured = StreamViewport.layout(in: portrait, partiallyOpen: false, folds: [], occlusions: [portrait])
        check(obscured.videoFrame.isEmpty, "fully obscured window cannot request a video resolution")
        check(StreamViewport.pixelSize(top.size, scale: 2) != StreamViewport.pixelSize(top.size, scale: 3),
              "unchanged point dimensions follow a display scale transition")
        let hd = CGSize(width: 1920, height: 1080)
        check(StreamViewport.fillScale(host: hd, viewport: CGSize(width: 960, height: 540)) == 1,
              "matching aspect ratios do not crop")
        check(abs(StreamViewport.fillScale(host: hd, viewport: CGSize(width: 960, height: 432)) - 1.25) < 0.001,
              "wide outer display fills without stretching")
        check(StreamViewport.fillScale(host: .zero, viewport: portrait.size) == 1, "wait for the first desktop frame")
        for screen in [portrait.size, landscape.size] {
            let trimmed = StreamViewport.Layout(videoFrame: CGRect(origin: .zero, size: screen).insetBy(dx: 0, dy: 22), trackpadFrame: nil)
            check(StreamViewport.clientArea(layout: trimmed, window: screen, display: screen, split: false) == screen, "full display ignores chrome")
            check(StreamViewport.clientArea(layout: trimmed, window: screen, display: screen, split: true) == trimmed.videoFrame.size, "split uses pane")
            check(StreamViewport.clientArea(layout: trimmed, window: trimmed.videoFrame.size, display: screen, split: false) == trimmed.videoFrame.size, "window uses video area")
        }
        for (screen, hinge) in [(portrait, fold), (landscape, vertical)] {
            let folded = StreamViewport.layout(in: screen, partiallyOpen: true, folds: [hinge])
            check(StreamViewport.clientArea(layout: folded, window: screen.size, display: screen.size, split: false) == folded.videoFrame.size, "fold uses video panel")
        }
        var lock = AdaptiveTarget()
        check(lock.resolve(nil) == nil, "outer display leaves host unchanged")
        check(lock.resolve(.zero) == nil, "transient empty display ignored")
        check(lock.resolve(portrait.size) == landscape.size, "inner pixels normalized to landscape")
        check(lock.resolve(nil) == landscape.size, "closing preserves target")
        check(lock.resolve(top.size) == landscape.size, "resizing cannot change target")
        var gate = ResolutionGate()
        let a = portrait.size, b = landscape.size, c = top.size
        check(gate.decision(target: a, now: 0, interval: 5) == .send, "first stable request is immediate")
        gate.record(a, now: 10)
        let wait = ResolutionDecision.wait(ResolutionCountdown(start: 10, end: 15))
        check(gate.decision(target: b, now: 11, interval: 5) == wait, "rotation waits")
        check(gate.decision(target: c, now: 14, interval: 5) == wait, "fold preserves deadline")
        check(gate.decision(target: a, now: 14, interval: 5) == .unchanged, "returning to original cancels change")
        check(gate.decision(target: b, now: 14, interval: 0) == .send, "zero removes limit")
        check(gate.decision(target: c, now: 15, interval: 5) == .send, "latest size eligible at deadline")
        check(ResolutionGate().decision(target: c, now: 11, interval: 5) == .send, "independent host")
        gate.record(c, now: 15)
        check(gate.decision(target: c, now: 35, interval: 5) == .unchanged, "no repeat after host fallback")
        check(gate.decision(target: .zero, now: 36, interval: 5) == .unchanged, "invalid target ignored")
        let pending = ViewportResolutionUpdate()
        var sent: [Int] = []
        pending.schedule(after: 0.01) { sent.append(1) }
        pending.schedule(after: 0.01) { sent.append(2) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(sent == [2], "fold burst sends only the latest viewport")
        pending.schedule(after: 0.01) { sent.append(3) }
        pending.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(sent == [2], "disappearance cancels a pending host update")
        pending.schedule(after: 0.01) { sent.append(4) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(sent == [2, 4], "new work after cancellation is accepted")
        var released: ViewportResolutionUpdate? = ViewportResolutionUpdate()
        released?.schedule(after: 0.01) { sent.append(5) }
        released = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(sent == [2, 4], "deallocation does not send a stale update")
        print("Passed \(checks) stream viewport assertions")
    }
}
