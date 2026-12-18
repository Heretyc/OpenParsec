import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum DesktopArrangement: String, CaseIterable {
    case automatic = "Automatic"
    case rows = "Stacked"
    case columns = "Side by Side"
}

struct DesktopLayout {
    let first: CGRect
    let second: CGRect
    let divider: CGRect
    let stacked: Bool
    let fixed: Bool

    init(size: CGSize, arrangement: DesktopArrangement, fraction: CGFloat, divisions: [CGRect]) {
        let fold = divisions.first { rect in
            guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0 else { return false }
            if rect.width > rect.height {
                return rect.minX <= 0 && rect.maxX >= size.width && rect.minY > 0 && rect.maxY < size.height
            }
            return rect.minY <= 0 && rect.maxY >= size.height && rect.minX > 0 && rect.maxX < size.width
        }
        fixed = fold != nil
        // Two wide desktops usually fit better in rows on a square inner display.
        stacked = fold.map { $0.width > $0.height } ??
            (arrangement == .rows || (arrangement == .automatic && size.width < size.height * 1.6))
        let extent = max(0, stacked ? size.height : size.width)
        let gap = min(12, extent / 4)
        let split = ((extent - gap) * min(0.75, max(0.25, fraction))).rounded(.down)
        if stacked {
            let end = fold?.minY ?? split
            let start = fold?.maxY ?? (split + gap)
            first = CGRect(x: 0, y: 0, width: size.width, height: end)
            second = CGRect(x: 0, y: start, width: size.width, height: extent - start)
            divider = CGRect(x: 0, y: end, width: size.width, height: start - end)
        } else {
            let end = fold?.minX ?? split
            let start = fold?.maxX ?? (split + gap)
            first = CGRect(x: 0, y: 0, width: end, height: size.height)
            second = CGRect(x: start, y: 0, width: extent - start, height: size.height)
            divider = CGRect(x: end, y: 0, width: start - end, height: size.height)
        }
    }
}
