import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Dispatch

// Pure geometry shared by the live controller and regression tests. Fold frames
// are in the containing view's coordinate space, just like reservedRegions.
enum StreamViewport {
    enum Posture: Equatable {
        case flat
        case tabletop
        case book
    }

    struct Layout: Equatable {
        var videoFrame: CGRect
        var trackpadFrame: CGRect?
        var posture: Posture = .flat
    }

    static func frame(in bounds: CGRect, partiallyOpen: Bool, folds: [CGRect]) -> CGRect {
        layout(in: bounds, partiallyOpen: partiallyOpen, folds: folds).videoFrame
    }

    static func layout(in bounds: CGRect, partiallyOpen: Bool, folds: [CGRect], occlusions: [CGRect] = []) -> Layout {
        guard isValid(bounds) else { return Layout(videoFrame: .zero, trackpadFrame: nil) }
        let horizontal = folds.filter { fold in
            partiallyOpen && isValid(fold) && fold.width > fold.height &&
            fold.minX <= bounds.minX && fold.maxX >= bounds.maxX &&
            fold.minY > bounds.minY && fold.maxY < bounds.maxY
        }
        if let fold = horizontal.min(by: { $0.minY < $1.minY }) {
            let upper = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: fold.minY - bounds.minY)
            let lower = CGRect(x: bounds.minX, y: fold.maxY, width: bounds.width, height: bounds.maxY - fold.maxY)
            let trackpad = unobscuredFrame(in: lower, occlusions: occlusions)
            return Layout(videoFrame: unobscuredFrame(in: upper, occlusions: occlusions),
                          trackpadFrame: isValid(trackpad) ? trackpad : nil, posture: .tabletop)
        }
        let vertical = folds.filter { fold in
            partiallyOpen && isValid(fold) && fold.height > fold.width &&
            fold.minY <= bounds.minY && fold.maxY >= bounds.maxY &&
            fold.minX > bounds.minX && fold.maxX < bounds.maxX
        }
        if let fold = vertical.min(by: { $0.minX < $1.minX }) {
            let left = CGRect(x: bounds.minX, y: bounds.minY, width: fold.minX - bounds.minX, height: bounds.height)
            let right = CGRect(x: fold.maxX, y: bounds.minY, width: bounds.maxX - fold.maxX, height: bounds.height)
            let trackpad = unobscuredFrame(in: right, occlusions: occlusions)
            return Layout(videoFrame: unobscuredFrame(in: left, occlusions: occlusions),
                          trackpadFrame: isValid(trackpad) ? trackpad : nil, posture: .book)
        }
        return Layout(videoFrame: unobscuredFrame(in: bounds, occlusions: occlusions), trackpadFrame: nil)
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite &&
            rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }

    // Each obstacle splits a candidate into four rectangles. Retaining all candidates
    // allows multiple camera or other occlusions without choosing an early local fit.
    private static func unobscuredFrame(in bounds: CGRect, occlusions: [CGRect]) -> CGRect {
        var candidates = [bounds]
        for obstacle in occlusions where isValid(obstacle) && bounds.intersects(obstacle) {
            candidates = candidates.flatMap { candidate -> [CGRect] in
                let cut = candidate.intersection(obstacle)
                guard isValid(cut) else { return [candidate] }
                return [
                    CGRect(x: candidate.minX, y: candidate.minY, width: cut.minX - candidate.minX, height: candidate.height),
                    CGRect(x: cut.maxX, y: candidate.minY, width: candidate.maxX - cut.maxX, height: candidate.height),
                    CGRect(x: candidate.minX, y: candidate.minY, width: candidate.width, height: cut.minY - candidate.minY),
                    CGRect(x: candidate.minX, y: cut.maxY, width: candidate.width, height: candidate.maxY - cut.maxY)
                ].filter(isValid)
            }
        }
        return candidates.max(by: { $0.width * $0.height < $1.width * $1.height }) ?? .zero
    }

    // Zoom the existing aspect-fit desktop without stretching its pixels.
    static func fillScale(host: CGSize, viewport: CGSize) -> CGFloat {
        guard host.width > 0, host.height > 0, viewport.width > 0, viewport.height > 0 else { return 1 }
        let x = viewport.width / host.width
        let y = viewport.height / host.height
        let factor = max(x, y) / min(x, y)
        return factor.isFinite ? max(1, factor) : 1
    }

    static func clientArea(layout: Layout, window: CGSize, display: CGSize, split: Bool) -> CGSize {
        guard layout.posture == .flat, !split, window.width > 0, window.height > 0,
              abs(window.width - display.width) < 1, abs(window.height - display.height) < 1
        else { return layout.videoFrame.size }
        return display
    }

    static func pixelSize(_ size: CGSize, scale: CGFloat) -> CGSize? {
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0 else { return nil }
        let width = (size.width * scale).rounded()
        let height = (size.height * scale).rounded()
        guard width.isFinite, height.isFinite, width >= 1, height >= 1,
              width < CGFloat(Int.max), height < CGFloat(Int.max) else { return nil }
        return CGSize(width: width, height: height)
    }

    static func needsResolutionUpdate(_ desired: CGSize, current: CGSize) -> Bool {
        desired != current
    }
}

struct PostureKeyboardPolicy {
    private var posture: StreamViewport.Posture = .flat
    private var manuallyDismissed = false
    private var automaticallyPresented = false

    mutating func update(posture next: StreamViewport.Posture, focused: Bool,
                         hardwareKeyboard: Bool, keyboardVisible: Bool) -> Bool? {
        let leavingAutomaticKeyboard = next != posture && next != .tabletop && automaticallyPresented
        if next != posture {
            posture = next
            manuallyDismissed = false
            automaticallyPresented = false
        }
        guard focused else { return nil }
        if leavingAutomaticKeyboard && keyboardVisible { return false }
        if hardwareKeyboard && automaticallyPresented {
            automaticallyPresented = false
            return keyboardVisible ? false : nil
        }
        guard next == .tabletop, !hardwareKeyboard, !keyboardVisible,
              !manuallyDismissed, !automaticallyPresented else { return nil }
        automaticallyPresented = true
        return true
    }

    mutating func userRequestedVisibility(_ visible: Bool) {
        manuallyDismissed = !visible
        automaticallyPresented = false
    }
}

// Main-thread-only: keep the most recent viewport and invalidate queued work on
// disappearance/backgrounding. The generation check also protects callbacks that
// have already been dequeued when cancelled.
final class ViewportResolutionUpdate {
    private var pending: DispatchWorkItem?
    private var generation = 0

    func cancel() {
        generation += 1
        pending?.cancel()
        pending = nil
    }

    func schedule(after delay: TimeInterval = 0.25, _ action: @escaping () -> Void) {
        cancel()
        let expected = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.generation == expected else { return }
            self.pending = nil
            action()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    deinit { pending?.cancel() }
}

struct ResolutionCountdown: Equatable {
    let start: TimeInterval
    let end: TimeInterval
}

enum ResolutionDecision: Equatable {
    case unchanged
    case send
    case wait(ResolutionCountdown)
}

// One gate per desktop. Host feedback may differ from the requested mode.
// Only an actual request advances the deadline.
struct ResolutionGate {
    private(set) var requested: CGSize?
    private var sentAt: TimeInterval = 0

    func decision(target: CGSize, now: TimeInterval, interval: TimeInterval) -> ResolutionDecision {
        guard target.width > 0, target.height > 0, target.width.isFinite, target.height.isFinite,
              target != requested else { return .unchanged }
        let end = sentAt + interval
        guard requested != nil, interval > 0, now < end else { return .send }
        return .wait(ResolutionCountdown(start: sentAt, end: end))
    }

    mutating func record(_ size: CGSize, now: TimeInterval) {
        requested = size
        sentAt = now
    }
}

#if canImport(Combine)
import Combine

final class ResolutionStatus: ObservableObject {
    @Published var countdown: ResolutionCountdown?
    @Published var requested: CGSize?
    @Published var reported: CGSize?
}
#endif

// Keep the first inner panel measurement for the lifetime of a connection.
struct AdaptiveTarget {
    private(set) var pixels: CGSize?

    mutating func resolve(_ inner: CGSize?) -> CGSize? {
        if pixels == nil, let inner = inner, inner.width.isFinite, inner.height.isFinite,
           inner.width > 0, inner.height > 0 {
            pixels = CGSize(width: max(inner.width, inner.height), height: min(inner.width, inner.height))
        }
        return pixels
    }
}
