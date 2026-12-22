import XCTest
@testable import LiftIQ

final class ProgressionServiceTests: XCTestCase {

    private let service = ProgressionService()

    private func makePlanned(repsMin: Int = 8, repsMax: Int = 12) -> PlannedExercise {
        PlannedExercise(
            id: "test",
            exerciseId: "bench-press",
            order: 1,
            sets: 3,
            repsMin: repsMin,
            repsMax: repsMax,
            rirTarget: nil,
            rpeTarget: nil,
            restSeconds: 90,
            warmUpSets: nil,
            notes: nil,
            isOptional: false
        )
    }

    /// One prior session: each (weightKg, reps) pair becomes a working set.
    private func makeLog(id: String = "log-1", sets: [(Double, Int)]) -> ExerciseLog {
        ExerciseLog(
            id: id,
            sessionId: "session-\(id)",
            exerciseId: "bench-press",
            exerciseName: "Bench Press",
            order: 1,
            groupType: .straight,
            sets: sets.enumerated().map { i, pair in
                SetLog(
                    id: "\(id)-set-\(i)",
                    setNumber: i + 1,
                    setType: .working,
                    weightKg: pair.0,
                    reps: pair.1,
                    rpe: nil,
                    isPersonalRecord: false,
                    completedAt: Date()
                )
            },
            notes: nil
        )
    }

    func testAllSetsAtMaxRepsSuggestsIncrease() {
        let log = makeLog(sets: [(60, 12), (60, 12), (60, 12)])
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 62.5) // 60 + 2.5 barbell increment
        XCTAssertFalse(suggestion?.isStalled ?? true)
    }

    func testRampingSetsAnchorToTopSetNotFirstSet() {
        // Lifter ramps 50→55→60 and maxes reps at the top: progression must
        // build on 60, not on the opening 50.
        let log = makeLog(sets: [(50, 12), (55, 12), (60, 12)])
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 62.5)
    }

    func testTopSetShortOfMaxHoldsAtTopWeight() {
        let log = makeLog(sets: [(50, 12), (60, 9)])
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 60)
        XCTAssertFalse(suggestion?.isStalled ?? true)
    }

    func testDeloadSessionDoesNotDragSuggestionBelowRecentBest() {
        // Last session was a light one; the week before, 80 kg was handled
        // for the rep floor. Suggest 80 again, not 42.5 — and the reason
        // still names 40 kg as where those reps happened.
        let deload = makeLog(id: "log-1", sets: [(40, 12), (40, 12)])
        let heavy = makeLog(id: "log-2", sets: [(80, 9), (80, 8)])
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [deload, heavy], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 80)
        XCTAssertEqual(suggestion?.reason, .increase(previousTopKg: 40))

        let partial = makeLog(id: "log-1", sets: [(40, 12), (40, 11), (40, 10)])
        let held = service.suggest(for: makePlanned(repsMin: 8, repsMax: 15), previousLogs: [partial, heavy], exerciseInfo: nil)
        XCTAssertEqual(held?.suggestedWeight, 80)
        XCTAssertEqual(held?.reason, .holdNearTarget(previousTopKg: 40, topReps: [12, 11, 10], repsToGo: 3))
    }

    func testTwoLighterSessionsInARowFollowTheLifter() {
        // 61 kg was owned three sessions ago, but the lifter has since chosen
        // 52 kg twice. That is a decision, not a deload: hold at 52, not 61.
        let heavy = makeLog(id: "log-3", sets: [(61, 9), (61, 8), (61, 8)])
        let light1 = makeLog(id: "log-2", sets: [(52, 10), (52, 9), (52, 7)])
        let light2 = makeLog(id: "log-1", sets: [(52, 11), (52, 9), (52, 7)])
        let held = service.suggest(for: makePlanned(), previousLogs: [light2, light1, heavy], exerciseInfo: nil)
        XCTAssertEqual(held?.suggestedWeight, 52)
        XCTAssertEqual(held?.reason, .holdFloorMissed(previousTopKg: 52, topReps: [11, 9, 7], bestReps: 11))

        // And an earned increase builds on what is being lifted now.
        let maxed = makeLog(id: "log-1", sets: [(52, 12), (52, 10), (52, 9)])
        let increase = service.suggest(for: makePlanned(), previousLogs: [maxed, light1, heavy], exerciseInfo: nil)
        XCTAssertEqual(increase?.suggestedWeight, 54.5)
    }

    func testOneLightSessionAfterTwoAtTheFloorStillFloors() {
        // Only the latest session is lighter: still treated as a deload.
        let heavy = makeLog(id: "log-2", sets: [(61, 9), (61, 8)])
        let light = makeLog(id: "log-1", sets: [(52, 10), (52, 9)])
        let held = service.suggest(for: makePlanned(), previousLogs: [light, heavy, heavy], exerciseInfo: nil)
        XCTAssertEqual(held?.suggestedWeight, 61)
    }

    func testThreeFloorMissesAtSameWeightSuggestsBackOff() {
        let fail = { (id: String) in self.makeLog(id: id, sets: [(60, 6), (60, 6), (60, 5)]) }
        let logs = [fail("log-1"), fail("log-2"), fail("log-3")]
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertTrue(suggestion?.isStalled ?? false)
        // ~10% back-off rounded down to a 2.5 kg increment: 60 * 0.9 = 54 → 52.5.
        XCTAssertEqual(suggestion?.suggestedWeight, 52.5)
    }

    func testFloorMissesAtDifferentWeightsAreNotAStall() {
        // The lifter just moved up to 62.5 and missed the floor once; the
        // earlier misses were at 60. Rebuilding after an increase is normal
        // double progression, not a stall.
        let logs = [
            makeLog(id: "log-1", sets: [(62.5, 6), (62.5, 6)]),
            makeLog(id: "log-2", sets: [(60, 7), (60, 6)]),
            makeLog(id: "log-3", sets: [(60, 6), (60, 6)]),
        ]
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertFalse(suggestion?.isStalled ?? true)
    }

    func testRepsWithinRangeNeverStalls() {
        // Holding a weight inside the rep range for many sessions is a hold,
        // not a stall warning.
        let hold = { (id: String) in self.makeLog(id: id, sets: [(60, 10), (60, 9), (60, 8)]) }
        let logs = (1...5).map { hold("log-\($0)") }
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertFalse(suggestion?.isStalled ?? true)
        XCTAssertEqual(suggestion?.suggestedWeight, 60)
    }

    // MARK: - Top set drives progression

    func testMixedSetsWithBestAtCeilingIncrease() {
        // 15/12/9 on an 8-15 plan: the first set reached the ceiling and no
        // set fell under the floor — that is a lifter ready to move up.
        let log = makeLog(sets: [(60, 15), (60, 12), (60, 9)])
        let suggestion = service.suggest(for: makePlanned(repsMin: 8, repsMax: 15), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 62.5)
        XCTAssertEqual(suggestion?.reason, .increase(previousTopKg: 60))
    }

    func testAllAboveFloorButShortOfCeilingHoldsNearTarget() {
        let log = makeLog(sets: [(60, 12), (60, 11), (60, 10)])
        let suggestion = service.suggest(for: makePlanned(repsMin: 8, repsMax: 15), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 60)
        XCTAssertEqual(suggestion?.reason, .holdNearTarget(previousTopKg: 60, topReps: [12, 11, 10], repsToGo: 3))
    }

    func testFloorMissOnLaterSetHoldsNotStall() {
        // One tired last set under the floor is drop-off, not a stall — even
        // three sessions in a row, because the best set keeps meeting it.
        let session = { (id: String) in self.makeLog(id: id, sets: [(60, 15), (60, 12), (60, 7)]) }
        let logs = [session("log-1"), session("log-2"), session("log-3")]
        let suggestion = service.suggest(for: makePlanned(repsMin: 8, repsMax: 15), previousLogs: logs, exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 60)
        XCTAssertEqual(suggestion?.reason, .holdFloorMissed(previousTopKg: 60, topReps: [15, 12, 7], bestReps: 15))
        XCTAssertFalse(suggestion?.isStalled ?? true)
    }

    func testThreeSessionsAllBelowFloorStall() {
        let fail = { (id: String) in self.makeLog(id: id, sets: [(60, 7), (60, 6), (60, 6)]) }
        let logs = [fail("log-1"), fail("log-2"), fail("log-3")]
        let suggestion = service.suggest(for: makePlanned(repsMin: 8, repsMax: 15), previousLogs: logs, exerciseInfo: nil)
        XCTAssertEqual(suggestion?.reason, .stall(stuckKg: 60, sessions: 3))
        XCTAssertEqual(suggestion?.suggestedWeight, 52.5)
    }

    func testBestSetAtFloorNeverStalls() {
        let session = { (id: String) in self.makeLog(id: id, sets: [(60, 9), (60, 7), (60, 7)]) }
        let logs = [session("log-1"), session("log-2"), session("log-3")]
        let suggestion = service.suggest(for: makePlanned(repsMin: 8, repsMax: 15), previousLogs: logs, exerciseInfo: nil)
        XCTAssertFalse(suggestion?.isStalled ?? true)
        XCTAssertEqual(suggestion?.suggestedWeight, 60)
    }

    func testStallNeedsALoadableBackoff() {
        // At one increment there is nothing to back off to; flagging a stall
        // that can't change the weight would just be noise.
        let fail = { (id: String) in self.makeLog(id: id, sets: [(2.5, 5), (2.5, 5), (2.5, 5)]) }
        let logs = [fail("log-1"), fail("log-2"), fail("log-3")]
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertFalse(suggestion?.isStalled ?? true)
        XCTAssertEqual(suggestion?.suggestedWeight, 2.5)
    }

    func testFirstSessionAtHigherWeightIsRebuilding() {
        let logs = [
            makeLog(id: "log-1", sets: [(62.5, 9), (62.5, 8), (62.5, 8)]),
            makeLog(id: "log-2", sets: [(60, 12), (60, 12), (60, 12)]),
        ]
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 62.5)
        XCTAssertEqual(suggestion?.reason, .holdRebuilding(previousTopKg: 62.5, topReps: [9, 8, 8], repsToGo: 3))
    }

    func testBodyweightAtCeilingSuggestsNoLoad() {
        let log = makeLog(sets: [(0, 15), (0, 15), (0, 15)])
        let suggestion = service.suggest(for: makePlanned(repsMin: 8, repsMax: 15), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 0)
        XCTAssertEqual(suggestion?.reason, .bodyweight(bestReps: 15))
    }

    // MARK: - Custom increments

    func testIncreaseUsesCustomBarbellIncrement() {
        let log = makeLog(sets: [(60, 12), (60, 12), (60, 12)])
        let custom = WeightIncrements(barbellKg: 1.25, dumbbellKg: 1, machineKg: 5)
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [log], exerciseInfo: nil, increments: custom)
        XCTAssertEqual(suggestion?.suggestedWeight, 61.25)
    }

    func testBackoffUsesCustomIncrement() {
        let fail = { (id: String) in self.makeLog(id: id, sets: [(60, 6), (60, 6), (60, 5)]) }
        let logs = [fail("log-1"), fail("log-2"), fail("log-3")]
        let custom = WeightIncrements(barbellKg: 5, dumbbellKg: 1, machineKg: 5)
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil, increments: custom)
        // 60 * 0.9 = 54 → rounded down to a 5 kg step = 50.
        XCTAssertEqual(suggestion?.suggestedWeight, 50)
        XCTAssertTrue(suggestion?.isStalled ?? false)
    }

    // MARK: - Loadable pound weights

    private func kg(_ lb: Double) -> Double { UnitConversionService.convertToKg(lb, from: .imperial) }
    private func lb(_ kg: Double?) -> Double { UnitConversionService.convertWeight(kg ?? 0, to: .imperial) }
    private let pounds = WeightIncrements.standard.loadable(in: .imperial)

    private func suggestLb(_ sessions: [(Double, Int)], increments: WeightIncrements? = nil) -> ProgressionSuggestion? {
        let logs = sessions.enumerated().map { i, s in
            makeLog(id: "log-\(i)", sets: [(kg(s.0), s.1), (kg(s.0), s.1)])
        }
        return service.suggest(
            for: makePlanned(), previousLogs: logs, exerciseInfo: nil, increments: increments ?? pounds
        )
    }

    func testPoundIncreaseIsATrueFivePoundStep() {
        XCTAssertEqual(lb(suggestLb([(360, 12)])?.suggestedWeight), 365, accuracy: 0.001)
    }

    func testAcceptingEveryPoundIncreaseNeverDrifts() {
        var weight = 135.0
        for step in 1...20 {
            let next = suggestLb([(weight, 12)])!.suggestedWeight
            weight = Double(UnitConversionService.convertWeight(next, to: .imperial).formatted(decimals: 1))!
            XCTAssertEqual(weight, 135 + Double(step) * 5)
        }
    }

    func testOddPoundHistoryLandsOnTheGrid() {
        let up = suggestLb([(371.2, 12)])
        XCTAssertEqual(lb(up?.suggestedWeight), 375, accuracy: 0.001)
        guard case .increase(let previous)? = up?.reason else { return XCTFail("expected an increase") }
        XCTAssertEqual(lb(previous), 370, accuracy: 0.001)
        XCTAssertEqual(lb(suggestLb([(371.2, 9)])?.suggestedWeight), 370, accuracy: 0.001)
        // Within a pound of the next weight, it is that weight.
        XCTAssertEqual(lb(suggestLb([(374.8, 12)])?.suggestedWeight), 380, accuracy: 0.001)
    }

    func testEveryPoundSuggestionIsAMultipleOfFive() {
        for tenth in stride(from: 250, through: 4000, by: 7) {
            let weight = Double(tenth) / 10
            // Increase, hold, stall back-off, new rep range (both ways).
            for history in [[(weight, 12)], [(weight, 9)], Array(repeating: (weight, 6), count: 3), [(weight, 3)], [(weight, 25)]] {
                let value = lb(suggestLb(history)?.suggestedWeight)
                XCTAssertGreaterThan(value, 0)
                XCTAssertEqual(value.remainder(dividingBy: 5), 0, accuracy: 0.001, "\(history)")
            }
        }
    }

    func testTwoAndAHalfPoundStepIsOptIn() {
        let micro = WeightIncrements(barbellKg: kg(2.5), dumbbellKg: kg(2.5), machineKg: kg(2.5)).loadable(in: .imperial)
        XCTAssertEqual(lb(suggestLb([(130, 12)], increments: micro)?.suggestedWeight), 132.5, accuracy: 0.001)
        XCTAssertEqual(lb(suggestLb([(132.5, 9)], increments: micro)?.suggestedWeight), 132.5, accuracy: 0.001)
    }

    func testTenPoundStepKeepsTheBarsOffset() {
        let big = WeightIncrements(barbellKg: kg(10), dumbbellKg: kg(10), machineKg: kg(10)).loadable(in: .imperial)
        XCTAssertEqual(lb(suggestLb([(135, 12)], increments: big)?.suggestedWeight), 145, accuracy: 0.001)
    }

    func testLightWholePoundDumbbellsAreKept() {
        XCTAssertEqual(lb(suggestLb([(12, 9)])?.suggestedWeight), 12, accuracy: 0.001)
        XCTAssertEqual(lb(suggestLb([(12, 12)])?.suggestedWeight), 15, accuracy: 0.001)
    }

    func testRoughDayStaysLoadableInPounds() {
        let easy = Readiness.adjusted(suggestLb([(185, 12)])!, level: .rough, exercise: nil, increments: pounds)
        XCTAssertEqual(lb(easy.suggestedWeight), 165, accuracy: 0.001)
    }

    func testPoundStepsBecomeKiloStepsForAKiloLifter() {
        let saved = WeightIncrements(barbellKg: kg(5), dumbbellKg: kg(5), machineKg: kg(10)).loadable(in: .metric)
        XCTAssertEqual(saved.barbellKg, 2.5)
        XCTAssertEqual(saved.machineKg, 5)
        XCTAssertEqual(WeightIncrements.standard.loadable(in: .metric), .standard)
    }

    func testSavedStepsNeverStoreTheUnit() throws {
        let data = try JSONEncoder().encode(pounds)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["barbellKg", "dumbbellKg", "machineKg"])
    }

    func testWholeWeightsPrintWithoutADecimal() {
        XCTAssertEqual(375.00000000000006.formatted(decimals: 1), "375")
        XCTAssertEqual(132.5.formatted(decimals: 1), "132.5")
    }

    // MARK: - Rep range changes

    func testRangeChangeToHigherRepsRederivesALighterWeight() {
        // 100 x 5 on the old 4-6 range, the plan is now 10-12. Holding 100
        // would fail every set; the Epley max (116.7) at 12 reps is ~83.3,
        // rounded down to 82.5.
        let log = makeLog(sets: [(100, 5), (100, 5), (100, 4)])
        let suggestion = service.suggest(for: makePlanned(repsMin: 10, repsMax: 12), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.reason, .newRepRange(previousTopKg: 100, previousReps: 5))
        XCTAssertEqual(suggestion?.suggestedWeight, 82.5)
        XCTAssertFalse(suggestion?.isStalled ?? true)
    }

    func testFiveRepsOnEightToTwelveRederives() {
        // A heavy 3-5 day's 100 x 5 graded against 8-12: three reps under the
        // floor is far enough. Epley 116.7 at 12 reps is ~83.3 → 82.5.
        let log = makeLog(sets: [(100, 5), (100, 5), (100, 5)])
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.reason, .newRepRange(previousTopKg: 100, previousReps: 5))
        XCTAssertEqual(suggestion?.suggestedWeight, 82.5)
    }

    func testRepeatedFarMissesAtOneWeightStillStall() {
        // Three sessions of 100 x 5 on 8-12: a stall, so the coach can offer a
        // change, at the lighter of the back-off (90) and re-derived (82.5).
        let fail = { (id: String) in self.makeLog(id: id, sets: [(100, 5), (100, 5), (100, 4)]) }
        let logs = [fail("log-1"), fail("log-2"), fail("log-3")]
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertEqual(suggestion?.reason, .stall(stuckKg: 100, sessions: 3))
        XCTAssertEqual(suggestion?.suggestedWeight, 82.5)
        XCTAssertTrue(suggestion?.isStalled ?? false)
    }

    func testRangeChangeToLowerRepsRederivesAHeavierWeight() {
        // 60 x 12 on 8-12, the plan is now 3-5: +2.5 kg would be a warm-up.
        // Epley max 84 at 5 reps is 72, rounded down to 70.
        let log = makeLog(sets: [(60, 12), (60, 12), (60, 11)])
        let suggestion = service.suggest(for: makePlanned(repsMin: 3, repsMax: 5), previousLogs: [log], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.reason, .newRepRange(previousTopKg: 60, previousReps: 12))
        XCTAssertEqual(suggestion?.suggestedWeight, 70)
    }

    func testAFewRepsOutsideTheRangeIsNotARangeChange() {
        // 6 reps on 8-12 is a floor miss (stall territory after three), and
        // 15 on 8-12 is a plain increase: neither re-derives the weight.
        let low = service.suggest(for: makePlanned(), previousLogs: [makeLog(sets: [(60, 6), (60, 6)])], exerciseInfo: nil)
        XCTAssertEqual(low?.suggestedWeight, 60)
        if case .newRepRange = low?.reason { XCTFail("6 of 8-12 is a floor miss") }
        let high = service.suggest(for: makePlanned(), previousLogs: [makeLog(sets: [(60, 15), (60, 14)])], exerciseInfo: nil)
        XCTAssertEqual(high?.reason, .increase(previousTopKg: 60))
    }

    // MARK: - Back-off after a stall

    func testBackoffIsNotUndoneByTheWeightThatStalled() {
        // Proven at 60, then three misses at 60 (stall, back off to 52.5).
        // The lifter does 52.5 x 10: the next suggestion builds from 52.5
        // instead of jumping straight back to the 60 that stalled.
        let backoff = makeLog(id: "log-1", sets: [(52.5, 10), (52.5, 9), (52.5, 9)])
        let miss = { (id: String) in self.makeLog(id: id, sets: [(60, 6), (60, 6), (60, 5)]) }
        let proven = makeLog(id: "log-5", sets: [(60, 9), (60, 8), (60, 8)])
        let logs = [backoff, miss("log-2"), miss("log-3"), miss("log-4"), proven]
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 52.5)
        XCTAssertEqual(suggestion?.reason, .holdNearTarget(previousTopKg: 52.5, topReps: [10, 9, 9], repsToGo: 2))
    }

    func testBackoffThatHitsTheCeilingMovesUpOneIncrement() {
        let backoff = makeLog(id: "log-1", sets: [(52.5, 12), (52.5, 11), (52.5, 10)])
        let miss = { (id: String) in self.makeLog(id: id, sets: [(60, 6), (60, 6), (60, 5)]) }
        let proven = makeLog(id: "log-5", sets: [(60, 9), (60, 8), (60, 8)])
        let logs = [backoff, miss("log-2"), miss("log-3"), miss("log-4"), proven]
        let suggestion = service.suggest(for: makePlanned(), previousLogs: logs, exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 55)
        XCTAssertEqual(suggestion?.reason, .increase(previousTopKg: 52.5))
    }

    func testOneLightSessionWithoutAStallStillFloorsAtRecentBest() {
        // The deload floor still works when nothing stalled.
        let light = makeLog(id: "log-1", sets: [(52.5, 10), (52.5, 9)])
        let proven = makeLog(id: "log-2", sets: [(60, 9), (60, 8)])
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [light, proven], exerciseInfo: nil)
        XCTAssertEqual(suggestion?.suggestedWeight, 60)
    }

    func testIncreaseEarnedLongAgoReestablishesFirst() {
        let log = makeLog(sets: [(60, 12), (60, 12), (60, 12)])
        let later = Date().addingTimeInterval(86_400 * Double(Constants.returnGapDays + 1))
        let suggestion = service.suggest(for: makePlanned(), previousLogs: [log], exerciseInfo: nil, now: later)
        XCTAssertEqual(suggestion?.suggestedWeight, 60)
        if case .returning(let kg, let weeks) = suggestion?.reason {
            XCTAssertEqual(kg, 60)
            XCTAssertEqual(weeks, 6)
        } else {
            XCTFail("expected .returning, got \(String(describing: suggestion?.reason))")
        }
        // A recent session still earns the increase.
        XCTAssertEqual(service.suggest(for: makePlanned(), previousLogs: [log], exerciseInfo: nil)?.suggestedWeight, 62.5)
    }
}
