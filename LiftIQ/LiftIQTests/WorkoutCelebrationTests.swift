import XCTest
@testable import LiftIQ

/// Full finish vs called early, what counts as earned today, and the next
/// plan day on the workout-complete screen.
final class WorkoutCelebrationTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func set(_ id: String, type: SetType = .working, kg: Double = 60, reps: Int = 10, done: Bool) -> SetLog {
        SetLog(
            id: id, setNumber: 1, setType: type,
            weightKg: done ? kg : 0, reps: done ? reps : 0,
            rpe: nil, isPersonalRecord: false,
            completedAt: done ? t0 : nil
        )
    }

    private func log(_ exerciseId: String, name: String? = nil, _ sets: [SetLog]) -> ExerciseLog {
        ExerciseLog(
            id: "log-\(exerciseId)", sessionId: "s1", exerciseId: exerciseId,
            exerciseName: name ?? exerciseId, order: 1, groupType: .straight, sets: sets, notes: nil
        )
    }

    private func session(_ logs: [ExerciseLog], templateId: String? = "day-1") -> WorkoutSession {
        WorkoutSession(
            id: "s1", userId: "u1", planId: "plan-1", workoutTemplateId: templateId, workoutName: "Upper Body",
            startedAt: t0, completedAt: t0.addingTimeInterval(3600), status: .completed,
            exerciseLogs: logs, durationSeconds: 3600, notes: nil, mood: nil
        )
    }

    private func increase(_ exerciseId: String, to kg: Double) -> ProgressionSuggestion {
        ProgressionSuggestion(
            exerciseId: exerciseId, suggestedWeight: kg, suggestedRepsMin: 8, suggestedRepsMax: 12,
            reason: .increase(previousTopKg: kg - 2.5)
        )
    }

    private func hold(_ exerciseId: String, at kg: Double) -> ProgressionSuggestion {
        ProgressionSuggestion(
            exerciseId: exerciseId, suggestedWeight: kg, suggestedRepsMin: 8, suggestedRepsMax: 12,
            reason: .holdNearTarget(previousTopKg: kg, topReps: [10, 9, 9], repsToGo: 2)
        )
    }

    private func day(_ id: String, _ name: String, number: Int) -> WorkoutTemplate {
        WorkoutTemplate(
            id: id, planId: "plan-1", dayNumber: number, name: name, targetMuscleGroups: [.chest],
            estimatedDurationMinutes: 60, exerciseGroups: [], notes: nil
        )
    }

    private func plan(_ workouts: [WorkoutTemplate]) -> WorkoutPlan {
        WorkoutPlan(
            id: "plan-1", userId: "u1", name: "Plan", templateType: .ppl, goal: .hypertrophy, weekCount: 6,
            currentWeek: 1, workoutsPerWeek: workouts.count, workouts: workouts, deloadWeek: nil,
            isActive: true, createdAt: t0, aiGenerated: true, aiPromptContext: nil
        )
    }

    // MARK: - Full vs early

    func testEveryWorkingSetDoneIsAFullFinish() {
        let s = session([
            log("bench", [set("w1", type: .warmUp, done: false), set("a", done: true), set("b", done: true)]),
            log("row", [set("c", done: true), set("d", type: .dropSet, done: true)]),
        ])
        let c = WorkoutCelebration.make(session: s, suggestions: [:], plan: nil)
        XCTAssertTrue(c.isFullFinish, "a skipped warm-up doesn't make it early")
        XCTAssertEqual(c.workingSetsDone, 4)
        XCTAssertEqual(c.workingSetsPlanned, 4)
        XCTAssertEqual(c.label, "Workout complete")
    }

    func testAnOpenWorkingSetIsAnEarlyFinish() {
        let s = session([
            log("bench", [set("a", done: true), set("b", done: true)]),
            log("row", [set("c", done: true), set("d", done: false)]),
        ])
        let c = WorkoutCelebration.make(session: s, suggestions: [:], plan: nil)
        XCTAssertFalse(c.isFullFinish)
        XCTAssertEqual(c.workingSetsDone, 3)
        XCTAssertEqual(c.label, "Workout logged")
        XCTAssertEqual(c.headline(workoutName: "Upper Body", seed: "s1"), CoachVoice.earlyFinishHeadline())
        XCTAssertEqual(
            c.coachLine(prs: [], unit: .imperial, seed: "s1"),
            CoachVoice.finishedEarly(setsDone: 3, seed: "s1")
        )
    }

    func testOneSkippedSetInTenStillCountsAsFinished() {
        let done = (0..<19).map { set("s\($0)", done: true) }
        let s = session([log("bench", done + [set("last", done: false)])])
        let c = WorkoutCelebration.make(session: s, suggestions: [:], plan: nil)
        XCTAssertTrue(c.isFullFinish, "one skipped set of 20 is still a finished workout")
        XCTAssertFalse(WorkoutCelebration.isFullFinish(done: 17, planned: 20))
        XCTAssertFalse(WorkoutCelebration.isFullFinish(done: 0, planned: 1))
    }

    func testReturnToRecentBestIsNotEarned() {
        // Light week at 40, the recent-best floor suggests 60 again: an
        // "increase" of 20 kg is a return, not progress.
        let back = ProgressionSuggestion(
            exerciseId: "bench", suggestedWeight: 60, suggestedRepsMin: 8, suggestedRepsMax: 12,
            reason: .increase(previousTopKg: 40)
        )
        let s = session([log("bench", [set("a", kg: 60, done: true)])])
        let c = WorkoutCelebration.make(session: s, suggestions: ["bench": back], plan: nil)
        XCTAssertTrue(c.earned.isEmpty)
    }

    func testSuggestionsAreReadPerPlanSlot() {
        var slotted = log("bench", name: "Bench Press", [set("a", kg: 62.5, done: true)])
        slotted.plannedExerciseId = "slot-heavy"
        let s = session([slotted])
        let bySlot = WorkoutCelebration.make(session: s, suggestions: ["slot-heavy": increase("bench", to: 62.5)], plan: nil)
        XCTAssertEqual(bySlot.earned.map(\.exerciseId), ["bench"])
        let byExercise = WorkoutCelebration.make(session: s, suggestions: ["bench": increase("bench", to: 62.5)], plan: nil)
        XCTAssertTrue(byExercise.earned.isEmpty, "a slotted log is never matched by exercise id")
    }

    func testBodyweightSetsCountByCompletionStamp() {
        // Pull-ups finish at weight 0; completedAt is what marks them done.
        var pullUp = set("a", kg: 0, reps: 8, done: true)
        pullUp.weightKg = 0
        let c = WorkoutCelebration.make(session: session([log("pull-up", [pullUp])]), suggestions: [:], plan: nil)
        XCTAssertTrue(c.isFullFinish)
    }

    func testNoWorkingSetsIsNeverAFullFinish() {
        let c = WorkoutCelebration.make(session: session([]), suggestions: [:], plan: nil)
        XCTAssertFalse(c.isFullFinish)
        XCTAssertEqual(c.workingSetsDone, 0)
        let line = c.coachLine(prs: [], unit: .metric, seed: "s1")
        XCTAssertFalse(line.contains("0 sets"))
    }

    func testFullFinishUsesThePerWorkoutHeadline() {
        let c = WorkoutCelebration.make(session: session([log("bench", [set("a", done: true)])]), suggestions: [:], plan: nil)
        XCTAssertEqual(
            c.headline(workoutName: "Upper Body", seed: "s1"),
            CoachVoice.completeHeadline(workoutName: "Upper Body", seed: "s1")
        )
    }

    // MARK: - Earned today

    func testIncreaseTakenIsEarned() {
        let s = session([log("bench", name: "Bench Press", [set("a", kg: 62.5, done: true), set("b", kg: 62.5, done: true)])])
        let c = WorkoutCelebration.make(session: s, suggestions: ["bench": increase("bench", to: 62.5)], plan: nil)
        XCTAssertEqual(c.earned, [WorkoutCelebration.EarnedIncrease(exerciseId: "bench", exerciseName: "Bench Press", weightKg: 62.5)])
        XCTAssertEqual(c.highlight(prs: [], unit: .metric), "Bench Press went up to **62.5 kg**.")
    }

    func testIncreaseNotTakenIsNotClaimed() {
        let s = session([log("bench", [set("a", kg: 60, done: true)])])
        let c = WorkoutCelebration.make(session: s, suggestions: ["bench": increase("bench", to: 62.5)], plan: nil)
        XCTAssertTrue(c.earned.isEmpty)
    }

    func testHoldIsNotEarnedEvenAtTheSameWeight() {
        let s = session([log("bench", [set("a", kg: 60, done: true)])])
        let c = WorkoutCelebration.make(session: s, suggestions: ["bench": hold("bench", at: 60)], plan: nil)
        XCTAssertTrue(c.earned.isEmpty)
    }

    func testWarmUpAtTheNewWeightDoesNotCount() {
        let s = session([log("bench", [set("w", type: .warmUp, kg: 62.5, done: true), set("a", kg: 60, done: true)])])
        let c = WorkoutCelebration.make(session: s, suggestions: ["bench": increase("bench", to: 62.5)], plan: nil)
        XCTAssertTrue(c.earned.isEmpty)
    }

    func testHighlightFallsBackToRecords() {
        let c = WorkoutCelebration.make(session: session([log("bench", [set("a", done: true)])]), suggestions: [:], plan: nil)
        let pr = PersonalRecord(
            id: "pr1", userId: "u1", exerciseId: "bench", exerciseName: "Bench Press", type: .weight,
            value: 60, previousValue: nil, achievedAt: t0, sessionId: "s1"
        )
        var e1rm = pr
        e1rm.id = "pr2"
        e1rm.type = .estimated1RM
        XCTAssertEqual(c.highlight(prs: [pr, e1rm], unit: .metric), "New personal best on Bench Press.")
        XCTAssertNil(c.highlight(prs: [], unit: .metric))
    }

    // MARK: - Next session

    func testNextWorkoutIsTheFollowingPlanDayAndWraps() {
        let p = plan([day("day-1", "Upper A", number: 1), day("day-2", "Lower A", number: 2)])
        let first = WorkoutCelebration.make(session: session([], templateId: "day-1"), suggestions: [:], plan: p)
        XCTAssertEqual(first.nextWorkoutName, "Lower A")
        let last = WorkoutCelebration.make(session: session([], templateId: "day-2"), suggestions: [:], plan: p)
        XCTAssertEqual(last.nextWorkoutName, "Upper A")
    }

    func testNoNextWorkoutWithoutAPlanDay() {
        let p = plan([day("day-1", "Full Body", number: 1)])
        XCTAssertNil(WorkoutCelebration.make(session: session([], templateId: "day-1"), suggestions: [:], plan: p).nextWorkoutName)
        XCTAssertNil(WorkoutCelebration.make(session: session([], templateId: "gone"), suggestions: [:], plan: plan([day("a", "A", number: 1), day("b", "B", number: 2)])).nextWorkoutName)
        XCTAssertNil(WorkoutCelebration.make(session: session([], templateId: "day-1"), suggestions: [:], plan: nil).nextWorkoutName)
    }

    func testCoachLineFollowsTheVoiceRules() {
        let p = plan([day("day-1", "Upper A", number: 1), day("day-2", "Lower A", number: 2)])
        let s = session([log("bench", name: "Bench", [set("a", kg: 62.5, done: true)])])
        let c = WorkoutCelebration.make(session: s, suggestions: ["bench": increase("bench", to: 62.5)], plan: p)
        for seed in (0..<16).map({ "s\($0)" }) {
            let line = c.coachLine(prs: [], unit: .metric, seed: seed)
            XCTAssertFalse(line.contains("!"))
            XCTAssertFalse(line.contains("AI"))
            XCTAssertTrue(line.hasSuffix("Lower A is next."), line)
        }
    }
}
