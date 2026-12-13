import XCTest
@testable import LiftIQ

/// Progression history is per plan slot, and Today and the workout screen
/// read it through the same `SlotHistory` matching. Bench twice a week is
/// the case that matters: volume day 10-12 on day-1, heavy day 3-5 on day-2.
@MainActor
final class SlotHistoryTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_760_000_000)

    private func planned(_ exerciseId: String, day: String, repsMin: Int, repsMax: Int) -> PlannedExercise {
        PlannedExercise(
            id: "slot-\(day)-\(exerciseId)", exerciseId: exerciseId, order: 1, sets: 3, repsMin: repsMin, repsMax: repsMax,
            rirTarget: nil, rpeTarget: nil, restSeconds: 90, warmUpSets: nil, notes: nil, isOptional: false
        )
    }

    private func day(_ id: String, _ name: String, _ slots: [PlannedExercise], number: Int) -> WorkoutTemplate {
        WorkoutTemplate(
            id: id, planId: "plan-1", dayNumber: number, name: name, targetMuscleGroups: [.chest],
            estimatedDurationMinutes: 60,
            exerciseGroups: slots.map {
                ExerciseGroup(id: "g-\($0.id)", groupType: .straight, exercises: [$0], restBetweenRoundsSeconds: nil)
            },
            notes: nil
        )
    }

    private lazy var volume = planned("bench", day: "day-1", repsMin: 10, repsMax: 12)
    private lazy var heavy = planned("bench", day: "day-2", repsMin: 3, repsMax: 5)
    private lazy var volumeDay = day("day-1", "Volume", [volume], number: 1)
    private lazy var plan = WorkoutPlan(
        id: "plan-1", userId: "u1", name: "Plan", templateType: .ppl, goal: .hypertrophy,
        weekCount: 6, currentWeek: 1, workoutsPerWeek: 2,
        workouts: [volumeDay, day("day-2", "Heavy", [heavy], number: 2)], deloadWeek: nil,
        isActive: true, createdAt: t0.addingTimeInterval(-86_400 * 120), aiGenerated: true, aiPromptContext: nil
    )

    /// A completed bench session. `slotId` nil = written before logs carried
    /// their plan slot.
    private func session(daysAgo: Double, planId: String = "plan-1", dayId: String, slotId: String?,
                         weight: Double, reps: [Int]) -> WorkoutSession {
        let at = t0.addingTimeInterval(-86_400 * daysAgo)
        let id = "s-\(dayId)-\(daysAgo)"
        var log = ExerciseLog(
            id: "\(id)-log", sessionId: id, exerciseId: "bench", exerciseName: "Bench",
            order: 1, groupType: .straight,
            sets: reps.enumerated().map { i, r in
                SetLog(id: "\(id)-\(i)", setNumber: i + 1, setType: .working, weightKg: weight, reps: r,
                       rpe: nil, isPersonalRecord: false, completedAt: at)
            },
            notes: nil
        )
        log.plannedExerciseId = slotId
        return WorkoutSession(
            id: id, userId: "u1", planId: planId, workoutTemplateId: dayId, workoutName: "Day",
            startedAt: at, completedAt: at.addingTimeInterval(3600), status: .completed, exerciseLogs: [log],
            durationSeconds: 3600, notes: nil, mood: nil
        )
    }

    private var heavySessions: [WorkoutSession] {
        [
            session(daysAgo: 1, dayId: "day-2", slotId: heavy.id, weight: 100, reps: [5, 5, 5]),
            session(daysAgo: 4, dayId: "day-2", slotId: heavy.id, weight: 100, reps: [5, 5, 4]),
            session(daysAgo: 8, dayId: "day-2", slotId: nil, weight: 100, reps: [5, 4, 4]),
        ]
    }

    private var volumeSession: WorkoutSession {
        session(daysAgo: 5, dayId: "day-1", slotId: volume.id, weight: 70, reps: [12, 11, 10])
    }

    private func makeVM(_ workout: FakeWorkoutService) -> WorkoutExecutionViewModel {
        workout.plans = [plan]
        workout.slotHistoryFromSessions = true
        return WorkoutExecutionViewModel(
            template: volumeDay,
            userId: "u1",
            planId: "plan-1",
            workoutService: workout,
            exerciseService: FakeExerciseService(),
            progressService: FakeProgressService(),
            progressionService: ProgressionService()
        )
    }

    // MARK: - Matching

    func testEachSlotReadsOnlyItsOwnHistoryWithOrWithoutSlotIds() {
        let shape = SlotHistory.PlanShape(plan: plan)
        let sessions = heavySessions + [volumeSession]

        let heavyLogs = SlotHistory.recentLogs(
            for: .init(exerciseId: "bench", slotId: heavy.id, dayId: "day-2"), in: sessions, plan: shape
        )
        XCTAssertEqual(heavyLogs.map(\.sessionId), heavySessions.map(\.id), "the slot-less day-2 log still counts")

        let volumeLogs = SlotHistory.recentLogs(
            for: .init(exerciseId: "bench", slotId: volume.id, dayId: "day-1"), in: sessions, plan: shape
        )
        XCTAssertEqual(volumeLogs.map(\.sessionId), [volumeSession.id])
    }

    func testOutsidePlanLogsAreAReferenceNeverProgressionInput() {
        let shape = SlotHistory.PlanShape(plan: plan)
        let slot = SlotHistory.Slot(exerciseId: "bench", slotId: volume.id, dayId: "day-1")

        // A sibling slot's sessions are neither history nor a reference.
        let siblingOnly = SlotHistory.lookup(for: slot, in: heavySessions, plan: shape)
        XCTAssertTrue(siblingOnly.logs.isEmpty)
        XCTAssertNil(siblingOnly.reference)

        let oldProgram = session(daysAgo: 30, planId: "old-plan", dayId: "old-day", slotId: "old-slot",
                                 weight: 65, reps: [10, 10, 10])
        let carried = SlotHistory.lookup(for: slot, in: heavySessions + [oldProgram], plan: shape)
        XCTAssertTrue(carried.logs.isEmpty, "an earlier program is not this slot's progression input")
        XCTAssertEqual(carried.reference?.sessionId, oldProgram.id)

        let withOwn = SlotHistory.lookup(for: slot, in: [volumeSession, oldProgram], plan: shape)
        XCTAssertEqual(withOwn.logs.map(\.sessionId), [volumeSession.id])
        XCTAssertNil(withOwn.reference, "no reference once the slot has its own history")
    }

    func testWithoutAPlanEverySessionCounts() {
        let lookup = SlotHistory.lookup(
            for: .init(exerciseId: "bench", slotId: nil, dayId: nil),
            in: heavySessions + [volumeSession], plan: .none
        )
        XCTAssertEqual(lookup.logs.count, 4, "no plan: every log of the exercise is history")
        XCTAssertEqual(lookup.logs.first?.sessionId, heavySessions[0].id, "newest first")
        XCTAssertNil(lookup.reference)
    }

    // MARK: - Workout screen

    func testVolumeDayWorkoutIgnoresHeavyDayHistory() async {
        let workout = FakeWorkoutService()
        workout.recentSessions = heavySessions
        let vm = makeVM(workout)
        defer { vm.stopTimers() }

        await vm.start(userUnitSystem: .metric)

        XCTAssertNil(vm.previousLogs["bench"], "no 'last time 100 x 5' on the volume day")
        XCTAssertNil(vm.progressionSuggestions["bench"])
        XCTAssertEqual(workout.slotLogsRequests.first?.slots.first?.slotId, volume.id)
    }

    func testWorkoutScreenAndTodayAgreeOnTheSuggestion() async throws {
        let workout = FakeWorkoutService()
        let sessions = heavySessions + [volumeSession]
        workout.recentSessions = sessions
        let vm = makeVM(workout)
        defer { vm.stopTimers() }

        await vm.start(userUnitSystem: .metric)

        let today = DashboardViewModel.currentSuggestions(
            plan: plan, sessions: sessions, progressionService: ProgressionService(), exercises: [:]
        )
        let todayVolume = try XCTUnwrap(today.first { $0.dayId == "day-1" }?.suggestion)
        XCTAssertEqual(vm.previousLogs["bench"]?.sessionId, volumeSession.id)
        XCTAssertEqual(vm.progressionSuggestions["bench"], todayVolume)
        XCTAssertLessThan(todayVolume.suggestedWeight, 100, "graded on 70 kg volume work, not the 100 kg heavy day")
    }

    func testNewProgramDoesNotHoldTheOldHeavyWeightForMoreReps() async {
        // Old program: heavy bench 3-5 at 100 kg and volume bench 10-12 at
        // 70 kg; the newest old session is the heavy day. New program: one
        // bench slot at 8-12. Pooling would hold 100 kg for 8 reps.
        let old = [
            session(daysAgo: 2, planId: "old-plan", dayId: "old-heavy", slotId: "old-heavy-bench", weight: 100, reps: [5, 5, 5]),
            session(daysAgo: 5, planId: "old-plan", dayId: "old-volume", slotId: "old-volume-bench", weight: 70, reps: [12, 12, 11]),
        ]
        let single = planned("bench", day: "new-day", repsMin: 8, repsMax: 12)
        let newDay = day("new-day", "Upper", [single], number: 1)
        var newPlan = plan
        newPlan.id = "new-plan"
        newPlan.workouts = [newDay]

        let workout = FakeWorkoutService()
        workout.plans = [newPlan]
        workout.recentSessions = old
        workout.slotHistoryFromSessions = true
        let vm = WorkoutExecutionViewModel(
            template: newDay, userId: "u1", planId: "new-plan",
            workoutService: workout, exerciseService: FakeExerciseService(),
            progressService: FakeProgressService(), progressionService: ProgressionService()
        )
        defer { vm.stopTimers() }

        await vm.start(userUnitSystem: .metric)

        XCTAssertNil(vm.progressionSuggestions["bench"], "no hold at the heavy weight")
        XCTAssertNil(vm.previousLogs["bench"], "no pre-filled 100 kg either")
        XCTAssertEqual(vm.referenceLogs["bench"]?.sessionId, old[0].id, "shown as a reference only")
    }
}
