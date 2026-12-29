import Testing
import Foundation
@testable import keyboard

struct GridMotionTests {
    @Test func edgeRowsKeepTheViewportCovered() {
        for count in [5, 6, 10, 101] {
            for first in 0...(count - 5) {
                let shown = GridMotion.window(count: count, first: first, expanded: true)
                #expect(shown.count <= 7)
                let resting = GridMotion.displacement(first: first, position: CGFloat(first))
                #expect(CGFloat(shown.lowerBound) - resting == CGFloat(first))
                for position in [0, CGFloat(first) - 0.25, CGFloat(first) + 0.5, CGFloat(count - 5)] {
                    let actual = min(max(position, 0), CGFloat(count - 5))
                    let offset = GridMotion.displacement(first: first, position: actual)
                    #expect(offset <= 0)
                    #expect(CGFloat(shown.count) + offset >= 5)
                }
            }
        }
    }

    @Test func reversingOneRowPreservesTheCurrentPosition() {
        for first in 0...5 {
            for fraction in [0, 0.25, 0.75, 1] as [CGFloat] {
                let position = CGFloat(first) + fraction
                func top(_ target: Int) -> CGFloat {
                    let rows = GridMotion.window(count: 11, first: target, expanded: true)
                    return CGFloat(rows.lowerBound) - GridMotion.displacement(first: target, position: position)
                }
                #expect(top(first) == top(first + 1))
            }
        }
    }

    @Test func emptyAndCollapsedLayoutsAreStable() {
        #expect(GridMotion.window(count: 0, first: 0, expanded: true).isEmpty)
        #expect(GridMotion.window(count: 2, first: 0, expanded: true) == 0..<2)
        #expect(GridMotion.window(count: 1, first: 0, expanded: false) == 0..<1)
    }
}
