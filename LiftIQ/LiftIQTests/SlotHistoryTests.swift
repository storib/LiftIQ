import XCTest
@testable import LiftIQ

/// Progression history is per plan slot, and Today and the workout screen
/// read it through the same `SlotHistory` matching. Bench twice a week is
/// the case that matters: volume day 10-12 on day-1, heavy day 3-5 on day-2.
@MainActor
final class SlotHistoryTests: XCTestCase {

    // Recent, not fixed: the workout screen grades history against the
    // session's start (an increase earned 6+ weeks ago becomes a return).
    private let t0 = Date()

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

        XCTAssertNil(vm.previousLog(forLogAt: 0), "no 'last time 100 x 5' on the volume day")
        XCTAssertNil(vm.suggestion(forLogAt: 0))
        XCTAssertEqual(workout.slotLogsRequests.first?.slots.first?.slotId, volume.id)
    }

    func testPoundWorkoutPrefillsALoadableWeightAndUnitSwitchRederivesIt() async throws {
        let workout = FakeWorkoutService()
        let odd = UnitConversionService.convertToKg(371.2, from: .imperial)
        let sessions = [session(daysAgo: 2, dayId: "day-1", slotId: volume.id, weight: odd, reps: [12, 12, 12])]
        workout.recentSessions = sessions
        workout.slotHistoryFromSessions = true
        let vm = makeVM(workout)
        defer { vm.stopTimers() }

        await vm.start(userUnitSystem: .imperial)

        let setId = try XCTUnwrap(vm.session.exerciseLogs[0].sets.first { $0.setType == .working }).id
        XCTAssertEqual(vm.suggestedSetInputs[setId]?.weight, "375")
        XCTAssertEqual(vm.todayChangeLabel(forLogIndex: 0), "up 5 lb today")
        for set in vm.session.exerciseLogs[0].sets {
            let ghost = vm.suggestedSetInputs[set.id]?.weight ?? ""
            XCTAssertFalse(ghost.contains("."), "\(set.setType) ghost \(ghost) lb")
        }
        let today = DashboardViewModel.currentSuggestions(
            plan: plan, sessions: sessions, progressionService: ProgressionService(), exercises: [:],
            increments: WeightIncrements.standard.loadable(in: .imperial)
        )
        XCTAssertEqual(vm.suggestion(forLogAt: 0)?.suggestedWeight, today.first?.suggestion.suggestedWeight)

        vm.unitSystem = .metric
        XCTAssertEqual(vm.suggestion(forLogAt: 0)?.suggestedWeight ?? 0, odd + 2.5, accuracy: 0.001)
        vm.unitSystem = .imperial
        XCTAssertEqual(vm.suggestedSetInputs[setId]?.weight, "375")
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
        XCTAssertEqual(vm.previousLog(forLogAt: 0)?.sessionId, volumeSession.id)
        XCTAssertEqual(vm.suggestion(forLogAt: 0), todayVolume)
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

        XCTAssertNil(vm.suggestion(forLogAt: 0), "no hold at the heavy weight")
        XCTAssertNil(vm.previousLog(forLogAt: 0), "no pre-filled 100 kg either")
        XCTAssertEqual(vm.referenceLog(forLogAt: 0)?.sessionId, old[0].id, "shown as a reference only")
    }

    // MARK: - One exercise, two slots in one session

    /// Bench twice on one day: a heavy top set 3-5 and a back-off 10-12.
    private lazy var topSlot = PlannedExercise(
        id: "slot-combo-top", exerciseId: "bench", order: 1, sets: 3, repsMin: 3, repsMax: 5,
        rirTarget: nil, rpeTarget: nil, restSeconds: 180, warmUpSets: nil, notes: nil, isOptional: false
    )
    private lazy var backOffSlot = PlannedExercise(
        id: "slot-combo-backoff", exerciseId: "bench", order: 2, sets: 3, repsMin: 10, repsMax: 12,
        rirTarget: nil, rpeTarget: nil, restSeconds: 90, warmUpSets: nil, notes: nil, isOptional: false
    )
    private lazy var comboDay = day("combo", "Bench Day", [topSlot, backOffSlot], number: 1)
    private lazy var comboPlan: WorkoutPlan = {
        var p = self.plan
        p.id = "combo-plan"
        p.workouts = [comboDay]
        return p
    }()

    private func slotLog(sessionId: String, order: Int, exerciseId: String, slotId: String,
                     weight: Double, reps: [Int], at: Date) -> ExerciseLog {
        var log = ExerciseLog(
            id: "\(sessionId)-\(slotId)-\(exerciseId)", sessionId: sessionId, exerciseId: exerciseId,
            exerciseName: exerciseId, order: order, groupType: .straight,
            sets: reps.enumerated().map { i, r in
                SetLog(id: "\(sessionId)-\(slotId)-\(i)", setNumber: i + 1, setType: .working, weightKg: weight,
                       reps: r, rpe: nil, isPersonalRecord: false, completedAt: at)
            },
            notes: nil
        )
        log.plannedExerciseId = slotId
        return log
    }

    private func comboSession(id: String, daysAgo: Double, logs: (String, Date) -> [ExerciseLog]) -> WorkoutSession {
        let at = t0.addingTimeInterval(-86_400 * daysAgo)
        return WorkoutSession(
            id: id, userId: "u1", planId: "combo-plan", workoutTemplateId: "combo", workoutName: "Bench Day",
            startedAt: at, completedAt: at.addingTimeInterval(3600), status: .completed, exerciseLogs: logs(id, at),
            durationSeconds: 3600, notes: nil, mood: nil
        )
    }

    /// Last bench day: top set 100 kg x 5,5,5 and back-off 70 kg x 12,12,12.
    private var lastComboSession: WorkoutSession {
        comboSession(id: "combo-1", daysAgo: 3) { id, at in
            [
                slotLog(sessionId: id, order: 1, exerciseId: "bench", slotId: topSlot.id, weight: 100, reps: [5, 5, 5], at: at),
                slotLog(sessionId: id, order: 2, exerciseId: "bench", slotId: backOffSlot.id, weight: 70, reps: [12, 12, 12], at: at),
            ]
        }
    }

    private func makeComboVM(_ workout: FakeWorkoutService) -> WorkoutExecutionViewModel {
        workout.plans = [comboPlan]
        workout.slotHistoryFromSessions = true
        return WorkoutExecutionViewModel(
            template: comboDay, userId: "u1", planId: "combo-plan",
            workoutService: workout, exerciseService: FakeExerciseService(),
            progressService: FakeProgressService(), progressionService: ProgressionService()
        )
    }

    func testSameExerciseInTwoSlotsGetsTwoSuggestionsFromEachSlotsOwnHistory() async throws {
        let workout = FakeWorkoutService()
        let prior = lastComboSession
        workout.recentSessions = [prior]
        let vm = makeComboVM(workout)
        defer { vm.stopTimers() }

        await vm.start(userUnitSystem: .metric)

        XCTAssertEqual(vm.session.exerciseLogs.map(\.exerciseId), ["bench", "bench"])
        XCTAssertNotEqual(vm.historyKey(for: vm.session.exerciseLogs[0]), vm.historyKey(for: vm.session.exerciseLogs[1]))

        // Each card's "last time" is its own slot's log.
        XCTAssertEqual(vm.previousLog(forLogAt: 0)?.id, prior.exerciseLogs[0].id)
        XCTAssertEqual(vm.previousLog(forLogAt: 1)?.id, prior.exerciseLogs[1].id)

        // Each slot is graded on its own sets against its own rep range.
        let top = try XCTUnwrap(vm.suggestion(forLogAt: 0))
        let backOff = try XCTUnwrap(vm.suggestion(forLogAt: 1))
        let service = ProgressionService()
        XCTAssertEqual(top, service.suggest(for: topSlot, previousLogs: [prior.exerciseLogs[0]], exerciseInfo: nil))
        XCTAssertEqual(backOff, service.suggest(for: backOffSlot, previousLogs: [prior.exerciseLogs[1]], exerciseInfo: nil))
        XCTAssertGreaterThan(top.suggestedWeight, 100)
        XCTAssertLessThan(backOff.suggestedWeight, 80, "the back-off is not graded on the 100 kg top set")
        XCTAssertEqual(top.suggestedRepsMax, 5)
        XCTAssertEqual(backOff.suggestedRepsMax, 12)

        // The second slot's prescription is no longer shadowed by the first.
        XCTAssertEqual(vm.plannedExercise(for: vm.session.exerciseLogs[1])?.id, backOffSlot.id)
        let backOffWorking = try XCTUnwrap(vm.session.exerciseLogs[1].sets.firstIndex { $0.setType == .working })
        XCTAssertEqual(vm.targetReps(exerciseLogIndex: 1, setIndex: backOffWorking), 10)
    }

    func testSwapClearsAndRecomputesOnlyItsOwnSlot() async throws {
        // An earlier bench day where the back-off slot was already done on
        // dumbbells at 30 kg.
        let dbSession = comboSession(id: "combo-0", daysAgo: 10) { id, at in
            [
                slotLog(sessionId: id, order: 1, exerciseId: "bench", slotId: topSlot.id, weight: 97.5, reps: [5, 5, 5], at: at),
                slotLog(sessionId: id, order: 2, exerciseId: "db-bench", slotId: backOffSlot.id, weight: 30, reps: [12, 12, 12], at: at),
            ]
        }
        let workout = FakeWorkoutService()
        workout.recentSessions = [lastComboSession, dbSession]
        let vm = makeComboVM(workout)
        defer { vm.stopTimers() }
        await vm.start(userUnitSystem: .metric)

        let topBefore = try XCTUnwrap(vm.suggestion(forLogAt: 0))
        let topPreviousBefore = vm.previousLog(forLogAt: 0)?.id
        XCTAssertEqual(vm.previousLog(forLogAt: 1)?.exerciseId, "bench")

        let dumbbellBench = Exercise(
            id: "db-bench", name: "Dumbbell Bench", primaryMuscleGroup: .chest, secondaryMuscleGroups: [],
            equipment: [.dumbbell], movementPattern: .horizontalPush, difficulty: .beginner,
            youtubeVideoId: "", instructions: "", tips: [], alternatives: [], isCompound: true, tags: []
        )
        vm.swapTargetExerciseLogIndex = 1
        await vm.swapExercise(newExercise: dumbbellBench)

        // The swapped slot now reads what dumbbell bench did in this slot.
        XCTAssertEqual(vm.session.exerciseLogs[1].plannedExerciseId, backOffSlot.id)
        XCTAssertEqual(vm.previousLog(forLogAt: 1)?.exerciseId, "db-bench")
        let backOff = try XCTUnwrap(vm.suggestion(forLogAt: 1))
        XCTAssertEqual(backOff.exerciseId, "db-bench")
        XCTAssertLessThan(backOff.suggestedWeight, 40, "graded on the 30 kg dumbbell sets, not 70 kg barbell")
        XCTAssertEqual(backOff.suggestedRepsMax, 12, "keeps the slot's 10-12 prescription")

        // The other bench slot is untouched.
        XCTAssertEqual(vm.session.exerciseLogs[0].exerciseId, "bench")
        XCTAssertEqual(vm.suggestion(forLogAt: 0), topBefore)
        XCTAssertEqual(vm.previousLog(forLogAt: 0)?.id, topPreviousBefore)
    }

    private func exercise(_ id: String, _ name: String) -> Exercise {
        Exercise(
            id: id, name: name, primaryMuscleGroup: .chest, secondaryMuscleGroups: [],
            equipment: [.dumbbell], movementPattern: .horizontalPush, difficulty: .beginner,
            youtubeVideoId: "", instructions: "", tips: [], alternatives: [], isCompound: true, tags: []
        )
    }

    /// The faded numbers behind empty fields are keyed by set id, which a
    /// swap keeps. They must come from the swapped-in lift, not the old one.
    func testSwapRebuildsGhostNumbersFromTheNewLiftsHistory() async throws {
        let dbSession = comboSession(id: "combo-0", daysAgo: 10) { id, at in
            [
                slotLog(sessionId: id, order: 1, exerciseId: "bench", slotId: topSlot.id, weight: 97.5, reps: [5, 5, 5], at: at),
                slotLog(sessionId: id, order: 2, exerciseId: "db-bench", slotId: backOffSlot.id, weight: 30, reps: [12, 12, 12], at: at),
            ]
        }
        let workout = FakeWorkoutService()
        workout.recentSessions = [lastComboSession, dbSession]
        let vm = makeComboVM(workout)
        defer { vm.stopTimers() }
        await vm.start(userUnitSystem: .metric)

        let working = try XCTUnwrap(vm.session.exerciseLogs[1].sets.firstIndex { $0.setType == .working })
        let before = try XCTUnwrap(Double(vm.ghostInput(exerciseLogIndex: 1, setIndex: working).weight))
        XCTAssertGreaterThanOrEqual(before, 70, "barbell back-off ghost before the swap")

        vm.swapTargetExerciseLogIndex = 1
        await vm.swapExercise(newExercise: exercise("db-bench", "Dumbbell Bench"))

        let after = try XCTUnwrap(Double(vm.ghostInput(exerciseLogIndex: 1, setIndex: working).weight))
        XCTAssertLessThan(after, 40, "dumbbell bench's own 30 kg history, not the barbell's 70 kg")
    }

    func testSwapToALiftWithNoHistoryStartsWithEmptyWeights() async throws {
        let workout = FakeWorkoutService()
        workout.recentSessions = [lastComboSession]
        let vm = makeComboVM(workout)
        defer { vm.stopTimers() }
        await vm.start(userUnitSystem: .metric)

        vm.swapTargetExerciseLogIndex = 1
        await vm.swapExercise(newExercise: exercise("cable-fly", "Cable Fly"))

        for setIndex in vm.session.exerciseLogs[1].sets.indices {
            XCTAssertEqual(vm.ghostInput(exerciseLogIndex: 1, setIndex: setIndex).weight, "",
                           "no history: no weight carried over from the barbell bench")
        }
        let working = try XCTUnwrap(vm.session.exerciseLogs[1].sets.firstIndex { $0.setType == .working })
        XCTAssertEqual(vm.ghostInput(exerciseLogIndex: 1, setIndex: working).reps, "10", "the slot's rep floor")

        // ✓ on empty fields can't log the old lift's weight.
        await vm.completeSet(exerciseLogIndex: 1, setIndex: working)
        XCTAssertEqual(vm.session.exerciseLogs[1].sets[working].weightKg, 0)
        XCTAssertNil(vm.session.exerciseLogs[1].sets[working].completedAt)
    }
}
