import XCTest
@testable import LiftIQ

/// The coach's fixed lines follow the voice rules for every variant, and the
/// variant for a given seed never changes between launches.
final class CoachVoiceTests: XCTestCase {

    private let banned = ["!", "AI", "algorithm", "generated", "crush", "beast", "smash", "grind"]

    private func allLines(seed: String) -> [String] {
        [
            CoachVoice.weightUp(exercise: "Bench", earnedWith: "135 lb × 12, 11, 10", newWeight: "140 lb", seed: seed),
            CoachVoice.beforeExercise(lastTime: "45 × 9, 8, 8", targetReps: 10, seed: seed),
            CoachVoice.firstTime(targetReps: "8-10", seed: seed),
            CoachVoice.afterSet(.aboveRange, logged: "140 lb × 15", seed: seed),
            CoachVoice.afterSet(.topOfRange, logged: "140 lb × 10", seed: seed),
            CoachVoice.afterSet(.inRange, logged: "140 lb × 9", seed: seed),
            CoachVoice.afterSet(.belowRange, logged: "140 lb × 6", seed: seed),
            CoachVoice.afterSet(.heavierHit, logged: "150 lb × 9", seed: seed),
            CoachVoice.afterSet(.heavierSolid, logged: "155 lb × 7", seed: seed),
            CoachVoice.afterSet(.heavierShort, logged: "145 lb × 3", planned: "135 lb", seed: seed),
            CoachVoice.afterSet(.heavierShort, logged: "145 lb × 3", seed: seed),
            CoachVoice.afterSet(.lighterAboveRange, logged: "115 lb × 15", seed: seed),
            CoachVoice.personalRecord(exercise: "Bench", record: "140 lb × 10", seed: seed),
            CoachVoice.warmUpDone(seed: seed),
            CoachVoice.exerciseFinished(exercise: "Bench", allSetsHit: true, seed: seed),
            CoachVoice.exerciseFinished(exercise: "Bench", allSetsHit: false, seed: seed),
            CoachVoice.completeHeadline(workoutName: "Upper Body", seed: seed),
            CoachVoice.workoutComplete(highlight: "Bench went up five.", nextSession: "Lower Body A is Tuesday", seed: seed),
            CoachVoice.workoutComplete(
                highlight: "Bench went up to **140 lb**. 2 more lifts moved up too.",
                nextSession: CoachVoice.nextUp(day: "Lower", increases: 3, seed: seed),
                seed: seed
            ),
            CoachVoice.finishedEarly(setsDone: 4, seed: seed),
            CoachVoice.finishedEarly(setsDone: 1, seed: seed),
            CoachVoice.sessionRanLong(),
        ]
    }

    func testEveryVariantFollowsTheVoiceRules() {
        // Enough seeds to land on every variant of every moment.
        for seed in (0..<64).map({ "session-\($0)" }) {
            for line in allLines(seed: seed) {
                for word in banned {
                    XCTAssertFalse(
                        line.range(of: word, options: word == "AI" ? [] : .caseInsensitive) != nil,
                        "\"\(line)\" contains \"\(word)\""
                    )
                }
                let sentences = line.replacingOccurrences(of: "**", with: "")
                    .split(whereSeparator: { ".?".contains($0) })
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                XCTAssertLessThanOrEqual(sentences.count, 4, line)
                // CoachText alternates accent on "**": an odd count would
                // leave the rest of the line accent-bold.
                XCTAssertEqual(line.components(separatedBy: "**").count % 2, 1, "unbalanced ** in \"\(line)\"")
            }
        }
    }

    func testVariantIsStableForASeedAndVariesAcrossSeeds() {
        let a = allLines(seed: "abc")
        XCTAssertEqual(a, allLines(seed: "abc"))
        let warmUps = Set((0..<20).map { CoachVoice.warmUpDone(seed: "s\($0)") })
        XCTAssertGreaterThan(warmUps.count, 1)
    }

    func testPluralsAndOptionalParts() {
        XCTAssertTrue(CoachVoice.finishedEarly(setsDone: 1, seed: "x").contains("1 set is 1 more"))
        let bare = CoachVoice.workoutComplete(highlight: nil, nextSession: nil, seed: "x")
        XCTAssertFalse(bare.hasPrefix(" "))
        XCTAssertFalse(bare.contains("  "))
        XCTAssertFalse(bare.contains("Tuesday"))
    }

    func testBeatingThePlanNeverReadsAsAMiss() {
        // Adrian, 2026-12: going heavier or past the range got negative lines.
        let negative = ["short", "under", "miss", "too easy", "light side", "heavy day"]
        for seed in (0..<64).map({ "s\($0)" }) {
            for result in [CoachVoice.SetResult.aboveRange, .topOfRange, .inRange, .heavierHit, .heavierSolid,
                           .lighterAboveRange] {
                let line = CoachVoice.afterSet(result, logged: "140 lb × 8", planned: "135 lb", seed: seed)
                    .lowercased()
                for word in negative where word != "short" || result != .heavierSolid {
                    XCTAssertFalse(line.contains(word), "\(result): \(line)")
                }
            }
        }
    }

    func testPerSetLinesNeverPromiseNextSession() {
        // Only the progression suggestion knows next session's weight.
        for seed in (0..<64).map({ "s\($0)" }) {
            for result in [CoachVoice.SetResult.aboveRange, .topOfRange, .inRange, .belowRange,
                           .heavierHit, .heavierSolid, .heavierShort, .lighterAboveRange] {
                let line = CoachVoice.afterSet(result, logged: "140 lb × 8", seed: seed)
                for phrase in ["holds next time", "hold here", "goes up", "weight goes up"] {
                    XCTAssertFalse(line.contains(phrase), line)
                }
            }
        }
    }
}
