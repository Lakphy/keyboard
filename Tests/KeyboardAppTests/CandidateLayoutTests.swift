import AppKit
import KeyboardCore
import Testing
@testable import keyboard

private final class LayoutFixtureEngine: ConversionEngine {
    let language = "zh-Hans"
    let words: [String]

    init(_ words: [String]) { self.words = words }

    func accepts(_ character: Character, after input: String) -> Bool { character == "k" }

    func convert(_ input: String) -> Conversion {
        Conversion(markedText: input, candidates: words.map { Candidate($0, consumed: input.count) })
    }
}

/// Exercise the row model and the same selection state used by InputSession
/// without constructing an application, panel, input source or shared runtime.
@MainActor struct CandidateLayoutTests {
    @Test func onlyUntypedChineseSuffixIsDimmed() throws {
        final class Fixture: ConversionEngine {
            let language = "zh-Hans"
            func accepts(_ character: Character, after input: String) -> Bool { true }
            func convert(_ input: String) -> Conversion {
                Conversion(markedText: input, candidates: [
                    Candidate("技术", consumed: input.count),
                    Candidate("计算机", consumed: input.count, isSupplementary: true),
                    Candidate("json", consumed: input.count, isSupplementary: true)
                ])
            }
        }
        let c = Composition(engine: Fixture())
        _ = c.handle(.character("j"))
        _ = c.handle(.character("s"))
        for _ in 0...1 {
            let layout = CandidateLayout(session: c, available: 397, limit: 9, catalog: nil)
            let cells = layout.rows.flatMap(\.cells)
            #expect(cells.map(\.completionStart) == [nil, 2, nil])
            #expect(cells.map(\.text) == ["技术", "计算机", "json"])
            _ = c.handle(.toggleExpansion)
        }
        #expect(c.handle(.select(1)) == .commit("计算机"))
    }

    private func compose(_ words: [String], expanded: Bool = false) -> Composition {
        let session = Composition(engine: LayoutFixtureEngine(words))
        #expect(session.handle(.character("k")) == .refresh)
        if expanded { #expect(session.handle(.toggleExpansion) == .refresh) }
        return session
    }

    @Test func apertureMatchesTheActualHitSlotsAfterWrappingAndScrolling() throws {
        let words = Array(repeating: ["你", "你好", "👋", "输入法", "候选词组"], count: 10).flatMap { $0 }
        for expanded in [false, true] {
            let session = compose(words, expanded: expanded)
            let layout = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
            for first in 0...max(0, layout.rows.count - 5) {
                let lines = GridMotion.rows(in: layout, first: first)
                for line in lines where (first..<(first+5)).contains(line.id) {
                    var x: CGFloat = 0
                    for cell in line.cells {
                        let frame = try #require(layout.focusFrame(selection: cell.id, row: line.id,
                                                                    start: first))
                        #expect(frame.minX == x + 2)
                        #expect(frame.maxX == x + cell.width - 2)
                        #expect(frame.minY == CGFloat(line.id - first) * 28 + 2)
                        #expect(frame.height == 24)
                        x += cell.width
                    }
                }
            }
            #expect(layout.focusFrame(selection: -1, row: 0, start: 0) == nil)
            #expect(layout.focusFrame(selection: 0, row: 0, start: 1) == nil)
        }
    }

    @Test func compactStripHasNativeFootprintAndHonorsCandidateLimit() throws {
        let words = ["开", "凯", "楷", "恺", "铠", "慨", "揩", "垲", "锴", "闿"]
        let session = compose(words)
        let layout = CandidateLayout(session: session, available: 1_200, limit: 7, catalog: nil)
        #expect(layout.size == CGSize(width: 397, height: 28))
        #expect(layout.more)
        #expect(layout.rows.count == 1)
        let cells = try #require(layout.rows.first?.cells)
        #expect(cells.map(\.text) == Array(words.prefix(7)))
        #expect(cells.map(\.number) == Array(1...7))
        #expect(session.pageSize == 7)
        #expect(session.handle(.character("8")) == .refresh)
        #expect(session.handle(.character("7")) == .commit("揩"))
    }

    @Test func onlyTheExpandedPanelAlignsTheApertureScrollbarAndCategoryTrack() throws {
        let session = compose(Array(repeating: "是", count: 42))
        let strip = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
        #expect(strip.size == CGSize(width: 397, height: 28))
        #expect(strip.rowInset == 0 && strip.rowTrailing == 0)
        let first = try #require(strip.focusFrame(selection: 0, row: 0, start: 0))
        #expect(first == CGRect(x: 2, y: 2, width: 37, height: 24))
        try #require(session.handle(.toggleExpansion) == .refresh)
        for width: CGFloat in [320, 397] {
            let grid = CandidateLayout(session: session, available: width, limit: 9, catalog: nil)
            #expect(grid.more && grid.size == CGSize(width: width, height: 182))
            let focus = try #require(grid.focusFrame(selection: 0, row: 0, start: 0))
            #expect(grid.rowInset + focus.minX == 6)
            #expect(grid.rowInset + focus.minY == 6)
            #expect((grid.rowTrailing - CandidateLayout.thumbWidth) / 2 == 6)
            let rail = 5 * CandidateLayout.tabWidth(in: width) + 2 * CandidateLayout.lensInset
            #expect(abs((width - rail) / 2 - 6) < 0.001)
            let bottom = grid.rowInset + CandidateLayout.gridHeight + CandidateLayout.trackGap
                + CandidateLayout.trackHeight
            #expect(grid.size.height - bottom == 6)
            for row in grid.rows {
                let occupied = row.cells.reduce(CGFloat.zero) { $0 + $1.width }
                #expect(occupied + grid.rowInset + grid.rowTrailing <= width)
            }
        }
    }

    @Test func narrowStripAndGridKeepLongCandidatesIntact() throws {
        let phrase = String(repeating: "自定义短语", count: 20)
        let words = [phrase, "开", "开心", "😁", "开心果", "凯"]
        let session = compose(words)
        let strip = CandidateLayout(session: session, available: 320, limit: 9, catalog: nil)
        #expect(strip.size == CGSize(width: 320, height: 28))
        #expect(strip.more)
        #expect(session.pageSize == 1)
        let first = try #require(strip.rows.first?.cells.first)
        #expect(first.text == phrase)
        #expect(session.handle(.character("2")) == .refresh)
        #expect(session.handle(.toggleExpansion) == .refresh)
        let grid = CandidateLayout(session: session, available: 320, limit: 9, catalog: nil)
        #expect(grid.expanded)
        #expect(grid.rows.flatMap(\.cells).contains { $0.text == "😁" })
        #expect(grid.size.width == 320)
        #expect(grid.rows.flatMap(\.cells).map(\.text) == words)
        #expect(grid.rows.first?.cells.count == 1)
        for row in grid.rows {
            #expect(row.cells.allSatisfy { $0.width.isFinite && $0.width > 0 })
            let width = row.cells.reduce(CGFloat.zero) { $0 + $1.width }
            #expect(width <= grid.size.width)
        }
        #expect(session.handle(.space) == .commit(phrase))
    }

    @Test func temporarilyTinyVisibleFrameNeverCreatesInvalidSlotWidths() {
        for expanded in [false, true] {
            let session = compose(["长词测试", "短"], expanded: expanded)
            for width: CGFloat in [0, 24, 30, 32, 35] {
                let layout = CandidateLayout(session: session, available: width, limit: 9, catalog: nil)
                let cells = layout.rows.flatMap(\.cells)
                #expect(!cells.isEmpty)
                #expect(cells.allSatisfy { $0.width.isFinite && $0.width > 0 })
            }
        }
    }

    @Test func gridCapsVisibleHeightAtFiveRowsAndRetainsOffscreenItems() {
        let words = (0..<32).map { String($0) }
        let session = compose(words, expanded: true)
        let grid = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
        #expect(grid.size == CGSize(width: 397, height: 5 * 28 + 42))
        #expect(grid.more)
        #expect(grid.rows.map { $0.cells.count } == [6, 6, 6, 6, 6, 2])
        #expect(grid.rows.flatMap(\.cells).map(\.id) == Array(words.indices))
        for row in grid.rows {
            #expect(row.cells.map(\.number) == (0..<row.cells.count).map { $0 + 1 })
        }
        #expect(session.handle(.highlight(28)) == .refresh)
        #expect(session.rowIndex == 4)
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.rowIndex == 5)
        #expect(session.pageStart == 30)
        #expect(session.selection == 31)
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.selection == 31)
        #expect(session.handle(.character("3")) == .refresh)
        #expect(session.handle(.character("2")) == .commit("31"))
    }

    @Test func keysUseActualWrappedRowsAndNeverSelectAnAdjacentRowByDigit() {
        let long = String(repeating: "键盘", count: 20)
        let session = compose(["甲", "乙", "丙", "丁", long, "戊", "己", "庚", "辛"], expanded: true)
        let grid = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
        #expect(grid.rows.map { $0.cells.count } == [4, 1, 4])
        #expect(!grid.more)
        #expect(session.handle(.highlight(3)) == .refresh)
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.selection == 4)
        #expect(session.pageStart == 4)
        #expect(session.handle(.character("2")) == .refresh)
        #expect(session.handle(.move(1)) == .refresh)
        #expect(session.rowIndex == 2)
        #expect(session.pageStart == 5)
        #expect(session.handle(.move(-1)) == .refresh)
        #expect(session.rowIndex == 1)
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.selection == 5)
        #expect(session.handle(.character("4")) == .commit("辛"))
    }

    @Test func positionsBelowCaretAndFlipsAboveAtBottomEdge() {
        let visible = NSRect(x: 0, y: 24, width: 1_280, height: 700)
        let normal = CandidatePosition.frame(
            size: CGSize(width: 397, height: 28),
            caret: NSRect(x: 120, y: 420, width: 0, height: 20), visible: visible)
        #expect(normal == NSRect(x: 104, y: 386, width: 397, height: 28))
        let flipped = CandidatePosition.frame(
            size: CGSize(width: 397, height: 182),
            caret: NSRect(x: 1_248, y: 52, width: 1, height: 18), visible: visible)
        #expect(flipped == NSRect(x: 883, y: 76, width: 397, height: 182))
    }

    @Test func clampsToTheSelectedDisplayInGlobalCoordinates() {
        let left = NSRect(x: -1_920, y: -420, width: 1_920, height: 1_080)
        let leftFrame = CandidatePosition.frame(
            size: CGSize(width: 397, height: 182),
            caret: NSRect(x: -1_913, y: -405, width: 1, height: 22), visible: left)
        #expect(leftFrame.minX == left.minX)
        #expect(leftFrame.minY == -377)
        #expect(left.contains(leftFrame))

        let lower = NSRect(x: 1_280, y: -1_080, width: 1_600, height: 1_000)
        let lowerFrame = CandidatePosition.frame(
            size: CGSize(width: 397, height: 28),
            caret: NSRect(x: 2_850, y: -440, width: 1, height: 18), visible: lower)
        #expect(lowerFrame.maxX == lower.maxX)
        #expect(lowerFrame.maxY == -446)
        #expect(lower.contains(lowerFrame))

        let small = NSRect(x: -320, y: 10, width: 310, height: 140)
        let clipped = CandidatePosition.frame(
            size: CGSize(width: 397, height: 182),
            caret: NSRect(x: -150, y: 40, width: 1, height: 20), visible: small)
        #expect(clipped == small)
    }
}

extension CandidateLayoutTests {
    @Test func ninthSingleCharacterCanBeSelectedWithMoreBelow() {
        let session = compose(["是", "时", "使", "市", "式", "视", "事", "室", "师", "试"])
        let layout = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
        #expect(layout.more)
        #expect(layout.rows.first?.cells.count == 9)
        #expect(session.handle(.character("9")) == .commit("师"))
    }

    @Test func mixedWidthsMoveByVisualSlotAndUseTheTargetRowNumbers() {
        let session = compose(["你好", "你好吗", "你", "尼", "泥", "呢", "腻", "拟", "逆", "倪", "妮"], expanded: true)
        let layout = CandidateLayout(session: session, available: 397, limit: 9, catalog: nil)
        #expect(layout.rows.map { $0.cells.count } == [5, 6])
        #expect(session.handle(.highlight(2)) == .refresh)
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.selection == 8)
        #expect(session.handle(.page(-1)) == .refresh)
        #expect(session.selection == 2)
        #expect(session.handle(.page(1)) == .refresh)
        #expect(session.handle(.character("4")) == .commit("逆"))
    }
}

extension CandidateLayoutTests {
    @Test func fastWidthsMatchSystemShapingAndNonHanziFallback() {
        let values = ["你","你好","天气真好","苹果公司","中华人民共和国","软件开发工程师招聘",
                      "零一二三四五六七八九", "𬉼", "✈️", "👨‍👩‍👧‍👦", "Swift 与中文", "hello", "字\u{fe00}", "👋你好"]
            + (1...64).map { String(repeating: "测", count: $0) }
        let font = NSFont.systemFont(ofSize: 16)
        for v in values {
            let measured = ceil((v as NSString).size(withAttributes: [.font:font]).width)
            let padding: CGFloat = ["✈️","👨‍👩‍👧‍👦","👋你好"].contains(v) ? 22 : 24
            #expect(CandidateLayout.naturalWidth(v) == max(41, measured + padding))
        }
    }
}
