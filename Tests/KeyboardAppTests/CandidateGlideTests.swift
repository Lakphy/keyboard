import SwiftUI
import Testing
@testable import keyboard

struct CandidateGlideTests {
    private let first = CGRect(x: 2, y: 2, width: 58, height: 24)

    @Test func sameWidthChoicesStretchInTheDirectionOfTravel() {
        for offset: CGFloat in [-62, 62] {
            let from = CandidateGlide(first.offsetBy(dx: 62, dy: 0))
            let to = from.rect.offsetBy(dx: offset, dy: 0)
            let path = KeyframeTimeline(initialValue: from) { from.path(to: to, enabled: true, spacing: false) }
            let middle = path.value(time: 0.065)
            #expect(middle.flow * offset > 0)
            #expect(middle.rect.width > first.width + 4)
            #expect(middle.rect.height < first.height)
            #expect(middle.rect.midY == first.midY)
            #expect(path.value(time: path.duration) == CandidateGlide(to))
        }
    }

    @Test func changingWordLengthKeepsTheLeadingEdgeFixed() {
        for width: CGFloat in [37, 68, 120, 368] {
            let from = CandidateGlide(first)
            let to = CGRect(x: 2, y: 2, width: width, height: 24)
            let path = KeyframeTimeline(initialValue: from) { from.path(to: to, enabled: true, spacing: false) }
            for frame in 0...48 {
                let rect = path.value(time: path.duration * Double(frame) / 48).rect
                #expect(abs(rect.minX - 2) < 0.001)
                #expect(rect.width > 36 && rect.maxX < 372)
            }
            #expect(path.value(time: path.duration).rect == to)
        }
    }

    @Test func verticalMovesStretchBetweenRows() {
        let from = CandidateGlide(first)
        let to = first.offsetBy(dx: 0, dy: CandidateLayout.height)
        let path = KeyframeTimeline(initialValue: from) { from.path(to: to, enabled: true, spacing: false) }
        let middle = path.value(time: 0.065).rect
        #expect(middle.height > first.height + 2)
        #expect(middle.width < first.width)
        #expect(abs(middle.midX - first.midX) < 0.001)
        #expect(path.value(time: path.duration).rect == to)
    }

    @Test func reversingMidFlightPicksUpBothEdges() {
        let from = CandidateGlide(first)
        let to = CGRect(x: 64, y: 2, width: 120, height: 24)
        let out = KeyframeTimeline(initialValue: from) { from.path(to: to, enabled: true, spacing: false) }
        let during = out.value(time: 0.085)
        let back = KeyframeTimeline(initialValue: during) {
            during.path(to: first, from: to, enabled: true, spacing: false)
        }
        #expect(during.front != during.tail)
        #expect(back.value(time: 0) == during)
        #expect(back.value(time: back.duration) == from)
    }

    @Test func repeatingAdvancesFasterButWrapsFromTheLogicalSelection() {
        let start = CandidateGlide(first)
        let second = first.offsetBy(dx: 62, dy: 0)
        let third = first.offsetBy(dx: 124, dy: 0)
        let single = KeyframeTimeline(initialValue: start) { start.path(to: second, enabled: true, spacing: false) }
        let during = single.value(time: 0.04)
        let repeated = KeyframeTimeline(initialValue: during) {
            during.path(to: third, from: second, enabled: true, spacing: false)
        }
        #expect(repeated.duration < single.duration / 2)
        #expect(repeated.value(time: 0) == during)
        #expect(repeated.value(time: repeated.duration).rect == third)

        let last = first.offsetBy(dx: 310, dy: 0)
        let nextRow = first.offsetBy(dx: 0, dy: CandidateLayout.height)
        let wrapped = KeyframeTimeline(initialValue: during) {
            during.path(to: nextRow, from: last, enabled: true, spacing: false)
        }
        #expect(abs(wrapped.value(time: 0.01).rect.midY - nextRow.midY) < 0.001)
    }

    @Test func wrappingGrowsAtTheDestinationWithoutCrossingOtherColumns() {
        let left = first.offsetBy(dx: 0, dy: CandidateLayout.height)
        let right = first.offsetBy(dx: 310, dy: 0)
        for (start, end) in [(left, right), (right, left)] {
            let from = CandidateGlide(start)
            let path = KeyframeTimeline(initialValue: from) { from.path(to: end, enabled: true, spacing: false) }
            #expect(path.value(time: 0.01).rect.width < end.width)
            for frame in 1...40 {
                let rect = path.value(time: path.duration * Double(frame) / 40).rect
                #expect(abs(rect.midY - end.midY) < 0.001)
                #expect(rect.minX >= end.minX - 0.1 && rect.maxX <= end.maxX + 0.1)
            }
            #expect(path.value(time: path.duration).rect == end)
        }
    }

    @Test func disabledMovementDoesNotScheduleSprings() {
        let from = CandidateGlide(first)
        let to = first.offsetBy(dx: 62, dy: 0)
        let path = KeyframeTimeline(initialValue: from) { from.path(to: to, enabled: false, spacing: false) }
        #expect(path.duration == 0)
    }
}
