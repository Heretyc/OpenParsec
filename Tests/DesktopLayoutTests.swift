import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct DesktopLayoutTests {
    static func main() {
        let square = CGSize(width: 800, height: 800)
        func layout(_ size: CGSize, _ mode: DesktopArrangement = .automatic, _ folds: [CGRect] = []) -> DesktopLayout {
            DesktopLayout(size: size, arrangement: mode, fraction: 0.5, divisions: folds)
        }
        precondition(layout(square).stacked)
        precondition(!layout(CGSize(width: 900, height: 390)).stacked)
        precondition(layout(CGSize(width: 320, height: 800)).stacked)
        let book = CGRect(x: 394, y: 0, width: 18, height: 800)
        let tabletop = CGRect(x: 0, y: 310, width: 800, height: 20)
        let side = layout(square, .rows, [book])
        precondition(side.fixed && !side.stacked && side.first.maxX == 394 && side.second.minX == 412)
        let rows = layout(square, .columns, [tabletop])
        precondition(rows.fixed && rows.stacked && rows.first.maxY == 310 && rows.second.minY == 330)
        precondition(!layout(square, .automatic, [CGRect(x: 0, y: 0, width: 30, height: 30)]).fixed)
        for mode in DesktopArrangement.allCases {
            for share: CGFloat in [-4, 0.25, 0.5, 0.75, 8] {
                for size in [square, CGSize(width: 390, height: 844), CGSize(width: 1280, height: 600)] {
                    let d = DesktopLayout(size: size, arrangement: mode, fraction: share, divisions: [])
                    let bounds = CGRect(origin: .zero, size: size)
                    precondition(bounds.contains(d.first) && bounds.contains(d.second))
                    precondition(d.first.intersection(d.second).isEmpty)
                    precondition(d.first.union(d.second) == bounds)
                    precondition(d.first.width >= size.width * 0.23 && d.first.height >= size.height * 0.23)
                    precondition(d.second.width >= size.width * 0.23 && d.second.height >= size.height * 0.23)
                }
            }
        }
        print("Passed desktop layout checks across 45 size, ratio and arrangement combinations plus fold cases")
    }
}
