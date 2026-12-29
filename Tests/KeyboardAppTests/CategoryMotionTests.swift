import KeyboardCore
import SwiftUI
import Testing
@testable import keyboard

struct CategoryMotionTests {
    private let cell = CandidateLayout.tabWidth(in: CandidateLayout.width)
    private let height = CandidateLayout.lensHeight

    private func rect(_ motion: CategoryMotion) -> CGRect {
        motion.frame(cell: cell, height: height)
    }

    @Test func allFiveStopsShareOneTrack() {
        for tab in CandidateCategory.allCases {
            let resting = CategoryMotion(tab)
            #expect(resting.flow == 0)
            #expect(rect(resting) == CGRect(x: CGFloat(tab.rawValue) * cell, y: 0, width: cell, height: height))
        }
    }

    @Test func springsStretchInBothDirectionsThenSettleAtTheSelectedTab() {
        for from in CandidateCategory.allCases {
            let start = CategoryMotion(from)
            for to in CandidateCategory.allCases where from != to {
                let timeline = KeyframeTimeline(initialValue: start) { start.path(to: to) }
                let middle = timeline.value(time: 0.08)
                #expect((middle.flow > 0) == (to.rawValue > from.rawValue))
                #expect(rect(middle).width > cell && rect(middle).height < height)
                #expect(rect(timeline.value(time: 0)) == rect(start))
                #expect(rect(timeline.value(time: timeline.duration)) == rect(CategoryMotion(to)))
                for tick in 0...60 {
                    let current = rect(timeline.value(time: timeline.duration * Double(tick) / 60))
                    #expect(current.minX >= -0.001 && current.maxX <= cell * 5 + 0.001)
                    #expect(current.width >= cell - 0.001 && current.width <= cell * 1.4)
                    #expect(abs(current.midY - height / 2) < 0.001)
                }
            }
        }
    }

    @Test func retargetingStartsAtTheCurrentBounds() {
        let start = CategoryMotion(.frequency)
        let outward = KeyframeTimeline(initialValue: start) { start.path(to: .structure) }
        let during = outward.value(time: 0.095)
        let reverse = KeyframeTimeline(initialValue: during) { during.path(to: .radical) }
        #expect(rect(reverse.value(time: 0)) == rect(during))
        #expect(rect(reverse.value(time: reverse.duration)) == rect(CategoryMotion(.radical)))
    }
}
