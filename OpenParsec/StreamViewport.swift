import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Dispatch

// Pure geometry shared by the live controller and regression tests. Fold frames
// are in the containing view's coordinate space, just like reservedRegions.
enum StreamViewport {
    struct Layout: Equatable {
        var videoFrame: CGRect
        var trackpadFrame: CGRect?
    }

    static func frame(in bounds: CGRect, partiallyOpen: Bool, folds: [CGRect]) -> CGRect {
        layout(in: bounds, partiallyOpen: partiallyOpen, folds: folds).videoFrame
    }

    static func layout(in bounds: CGRect, partiallyOpen: Bool, folds: [CGRect], occlusions: [CGRect] = []) -> Layout {
        guard isValid(bounds) else { return Layout(videoFrame: .zero, trackpadFrame: nil) }
        let cuts = folds.filter { fold in
            partiallyOpen && isValid(fold) && fold.width > fold.height &&
            fold.minX <= bounds.minX && fold.maxX >= bounds.maxX &&
            fold.minY > bounds.minY && fold.maxY < bounds.maxY
        }
        guard let fold = cuts.min(by: { $0.minY < $1.minY }) else {
            return Layout(videoFrame: unobscuredFrame(in: bounds, occlusions: occlusions), trackpadFrame: nil)
        }
        let upper = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: fold.minY - bounds.minY)
        let lower = CGRect(x: bounds.minX, y: fold.maxY, width: bounds.width, height: bounds.maxY - fold.maxY)
        let trackpad = unobscuredFrame(in: lower, occlusions: occlusions)
        return Layout(videoFrame: unobscuredFrame(in: upper, occlusions: occlusions),
                      trackpadFrame: isValid(trackpad) ? trackpad : nil)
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
