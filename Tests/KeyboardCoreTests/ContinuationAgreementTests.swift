import Testing
@testable import KeyboardPinyin

struct ContinuationAgreementTests {
    @Test func weakSuffixOnlyReinforcesIndependentlySupportedWholeWords() {
        let supported = AssociationModel.history("天气")
        let adjacentOnly = AssociationModel.history("明天")
        let missing = AssociationModel.history("以后")
        let single = AssociationModel.history("的")
        let weak = AssociationModel.history("周末")
        let distant = TopicIndex.Signal(adjacent: 0.01, related: 0.005)
        var signals = [supported: distant, adjacentOnly: TopicIndex.Signal(adjacent: 0.01),
                       single: distant, weak: distant]
        AssociationModel.corroborate([supported: 0.85, adjacentOnly: 0.5, missing: 0.5,
                                       single: 0.5, weak: 0.001], in: &signals)
        #expect(abs((signals[supported]?.adjacent ?? 0) - 0.31) < 1e-9)
        #expect(signals[supported]?.related == distant.related)
        #expect(signals[adjacentOnly]?.adjacent == 0.01)
        #expect(signals[missing] == nil)
        #expect(signals[single]?.adjacent == distant.adjacent)
        #expect(signals[weak]?.adjacent == distant.adjacent)
    }
}
