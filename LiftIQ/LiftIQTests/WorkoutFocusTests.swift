import XCTest
@testable import LiftIQ

/// Focused workout mode: which exercise is active, which set is current,
/// auto-advance, steppers, the RPE setting and the coach's set feedback.
@MainActor
final class WorkoutFocusTests: XCTestCase {

    // MARK: - Fixtures

    private func makeSet(_ id: String, _ type: SetType = .working) -> SetLog {
        SetLog(id: id, setNumber: 1, setType: type, weightKg: 0, reps: 0, rpe: nil,
               isPersonalRecord: false, completedAt: nil)
    }

    private func makeLog(_ id: String, sets: [SetLog]) -> ExerciseLog {
        ExerciseLog(id: id, sessionId: "s", exerciseId: "ex-\(id)", exerciseName: id.uppercased(),
                    order: 0, groupType: .straight, sets: sets, notes: nil)
    }

    private func makePlanned(id: String, exerciseId: String, sets: Int = 3) -> PlannedExercise {
        PlannedExercise(
            id: id, exerciseId: exerciseId, order: 1, sets: sets,
            repsMin: 8, repsMax: 10, rirTarget: nil, rpeTarget: nil,
            restSeconds: 90, warmUpSets: nil, notes: nil, isOptional: false
        )
    }

    private func makeTemplate(_ groups: [ExerciseGroup]) -> WorkoutTemplate {
        WorkoutTemplate(
            id: "tmpl-1", planId: "plan-1", dayNumber: 1, name: "Test Day",
            targetMuscleGroups: [.chest], estimatedDurationMinutes: 60,
            exerciseGroups: groups, notes: nil
        )
    }

    // The default is built in the body: a default-argument expression runs
    // nonisolated, and the fakes' initializers are main-actor isolated.
    private func makeVM(_ groups: [ExerciseGroup], progress: FakeProgressService? = nil) -> WorkoutExecutionViewModel {
        let progress = progress ?? FakeProgressService()
        return WorkoutExecutionViewModel(
            template: makeTemplate(groups),
            userId: "u1",
            planId: nil,
            workoutService: FakeWorkoutService(),
            exerciseService: FakeExerciseService(),
            progressService: progress,
            progressionService: ProgressionService()
        )
    }

    /// Two straight exercises. The first two straight groups each get the
    /// synthesized two-set warm-up ramp, so every log is W W 1 2 3.
    private func twoStraightExercises() -> [ExerciseGroup] {
        [
            ExerciseGroup(id: "g1", groupType: .straight,
                          exercises: [makePlanned(id: "p1", exerciseId: "bench")], restBetweenRoundsSeconds: nil),
            ExerciseGroup(id: "g2", groupType: .straight,
                          exercises: [makePlanned(id: "p2", exerciseId: "row")], restBetweenRoundsSeconds: nil),
        ]
    }

    private func superset() -> [ExerciseGroup] {
        [
            ExerciseGroup(id: "g1", groupType: .superset, exercises: [
                makePlanned(id: "p1", exerciseId: "curl"),
                makePlanned(id: "p2", exerciseId: "pushdown"),
            ], restBetweenRoundsSeconds: 60),
        ]
    }

    private func complete(_ vm: WorkoutExecutionViewModel, log: Int, set: Int, weight: String = "100", reps: String = "10") async {
        let id = vm.session.exerciseLogs[log].sets[set].id
        vm.setInputs[id] = SetInput(weight: weight, reps: reps, rpe: vm.setInputs[id]?.rpe ?? "")
        await vm.completeSet(exerciseLogIndex: log, setIndex: set)
    }

    // MARK: - Pure rules

    func testBlocksSplitStraightGroupsAndKeepSupersetsTogether() {
        let groups = [
            ExerciseGroup(id: "g1", groupType: .straight, exercises: [
                makePlanned(id: "a", exerciseId: "a"), makePlanned(id: "b", exerciseId: "b"),
            ], restBetweenRoundsSeconds: nil),
            ExerciseGroup(id: "g2", groupType: .superset, exercises: [
                makePlanned(id: "c", exerciseId: "c"), makePlanned(id: "d", exerciseId: "d"),
            ], restBetweenRoundsSeconds: 60),
        ]
        let blocks = WorkoutFocus.blocks(logCount: 5, groupMap: [0: 0, 1: 0, 2: 1, 3: 1], groups: groups)
        XCTAssertEqual(blocks.map(\.logIndices), [[0], [1], [2, 3], [4]])
        XCTAssertEqual(blocks.map(\.isGrouped), [false, false, true, false])
        XCTAssertNil(blocks[3].groupIndex, "an unmapped log is its own block")
    }

    func testActiveBlockFollowsThePinElseFirstUnfinished() {
        let logs = [makeLog("a", sets: [makeSet("a1")]), makeLog("b", sets: [makeSet("b1")]), makeLog("c", sets: [makeSet("c1")])]
        let blocks = WorkoutFocus.blocks(logCount: 3, groupMap: [:], groups: [])
        XCTAssertEqual(WorkoutFocus.activeBlockIndex(blocks: blocks, logs: logs, completed: ["a1"], pinnedLogId: nil), 1)
        XCTAssertEqual(WorkoutFocus.activeBlockIndex(blocks: blocks, logs: logs, completed: ["a1"], pinnedLogId: "a"), 0,
                       "a reopened finished exercise stays active")
        XCTAssertEqual(WorkoutFocus.activeBlockIndex(blocks: blocks, logs: logs, completed: ["a1"], pinnedLogId: "gone"), 1,
                       "a pin to a removed log falls back")
        XCTAssertNil(WorkoutFocus.activeBlockIndex(blocks: blocks, logs: logs, completed: ["a1", "b1", "c1"], pinnedLogId: nil))
    }

    func testNextUnfinishedWrapsToSkippedExercises() {
        let logs = [makeLog("a", sets: [makeSet("a1")]), makeLog("b", sets: [makeSet("b1")]), makeLog("c", sets: [makeSet("c1")])]
        let blocks = WorkoutFocus.blocks(logCount: 3, groupMap: [:], groups: [])
        XCTAssertEqual(WorkoutFocus.nextUnfinishedBlockIndex(after: 0, blocks: blocks, logs: logs, completed: ["a1"]), 1)
        XCTAssertEqual(WorkoutFocus.nextUnfinishedBlockIndex(after: 2, blocks: blocks, logs: logs, completed: ["c1"]), 0)
        XCTAssertNil(WorkoutFocus.nextUnfinishedBlockIndex(after: 1, blocks: blocks, logs: logs, completed: ["a1", "b1", "c1"]))
    }

    func testGroupedBlockAlternatesRoundByRoundWarmUpsFirst() {
        let logs = [
            makeLog("a", sets: [makeSet("aw", .warmUp), makeSet("a1"), makeSet("a2")]),
            makeLog("b", sets: [makeSet("b1"), makeSet("b2")]),
        ]
        let block = WorkoutFocus.Block(groupIndex: 0, logIndices: [0, 1], isGrouped: true)
        let ids = WorkoutFocus.orderedSets(in: block, logs: logs).map { logs[$0.logIndex].sets[$0.setIndex].id }
        XCTAssertEqual(ids, ["aw", "a1", "b1", "a2", "b2"])
    }

    func testCurrentSetPrefersTheLiftersPickWhileItIsOpen() {
        let logs = [makeLog("a", sets: [makeSet("a1"), makeSet("a2"), makeSet("a3")])]
        let block = WorkoutFocus.Block(groupIndex: nil, logIndices: [0], isGrouped: false)
        XCTAssertEqual(WorkoutFocus.currentSet(in: block, logs: logs, completed: [], preferredSetId: "a3")?.setIndex, 2)
        XCTAssertEqual(WorkoutFocus.currentSet(in: block, logs: logs, completed: ["a3"], preferredSetId: "a3")?.setIndex, 0)
        XCTAssertNil(WorkoutFocus.currentSet(in: block, logs: logs, completed: ["a1", "a2", "a3"], preferredSetId: nil))
    }

    func testStepSizesAndSetResults() {
        XCTAssertEqual(WorkoutFocus.weightStep(incrementKg: 2.5, unit: .imperial), 5)
        XCTAssertEqual(WorkoutFocus.weightStep(incrementKg: 2.5, unit: .metric), 2.5)
        XCTAssertEqual(WorkoutFocus.weightStep(incrementKg: 1.25, unit: .metric), 1.25)
        XCTAssertEqual(WorkoutFocus.weightStep(incrementKg: UnitConversionService.convertToKg(2.5, from: .imperial), unit: .imperial), 2.5)
        XCTAssertEqual(WorkoutFocus.stepped(2.5, by: -5), 0, "never below zero")
        XCTAssertEqual(WorkoutFocus.setResult(value: 11, min: 8, max: 10), .aboveRange)
        XCTAssertEqual(WorkoutFocus.setResult(value: 10, min: 8, max: 10), .topOfRange)
        XCTAssertEqual(WorkoutFocus.setResult(value: 8, min: 8, max: 10), .inRange)
        XCTAssertEqual(WorkoutFocus.setResult(value: 6, min: 8, max: 10), .belowRange)
    }

    func testSetResultsWeighTheWeightAgainstTheSuggestion() {
        func result(_ reps: Int, at kg: Double, planned: Double?, min: Int = 8, max: Int = 12) -> CoachVoice.SetResult {
            WorkoutFocus.setResult(value: reps, min: min, max: max, loggedKg: kg, plannedKg: planned)
        }
        // Adrian's report: heavier than suggested is never a miss.
        XCTAssertEqual(result(9, at: 70, planned: 60), .heavierHit)
        XCTAssertEqual(result(14, at: 70, planned: 60), .heavierHit, "heavier and past the range")
        XCTAssertEqual(result(7, at: 70, planned: 61), .heavierSolid, "155 × 7 beats 135 × 8 by Epley")
        XCTAssertEqual(result(3, at: 66, planned: 61), .heavierShort, "145 × 3 is less work than 135 × 8")
        XCTAssertEqual(result(3, at: 84, planned: 61), .heavierSolid, "185 × 3 is more")
        XCTAssertTrue(WorkoutFocus.isOnTarget(.heavierHit))
        XCTAssertFalse(WorkoutFocus.isOnTarget(.heavierSolid), "under the floor: progression holds")
        XCTAssertFalse(WorkoutFocus.isOnTarget(.heavierShort))
        // Lighter by choice: extra reps are expected, not "too easy".
        XCTAssertEqual(result(15, at: 52, planned: 61), .lighterAboveRange)
        XCTAssertEqual(result(6, at: 52, planned: 61), .belowRange)
        XCTAssertEqual(result(10, at: 52, planned: 61), .inRange)
        // Same weight, give or take lb ↔ kg rounding: reps decide.
        XCTAssertEqual(result(6, at: 61.2, planned: 61.235), .belowRange)
        XCTAssertEqual(result(15, at: 61.235, planned: 61.235), .aboveRange)
        // No suggestion (first time on a lift): reps decide.
        XCTAssertEqual(result(6, at: 100, planned: nil), .belowRange)
        // Added load on a bodyweight movement.
        XCTAssertEqual(result(5, at: 10, planned: 0), .heavierSolid)
        XCTAssertEqual(result(10, at: 0, planned: 0), .inRange)
        // A loaded hold trades seconds for weight by load × time.
        XCTAssertEqual(
            WorkoutFocus.setResult(value: 25, min: 30, max: 60, loggedKg: 40, plannedKg: 30, tracksTime: true),
            .heavierSolid
        )
        XCTAssertEqual(
            WorkoutFocus.setResult(value: 10, min: 30, max: 60, loggedKg: 40, plannedKg: 30, tracksTime: true),
            .heavierShort
        )
        XCTAssertEqual(WorkoutFocus.loggedDescription(weightKg: 0, reps: 12, heldSeconds: 0, tracksTime: false, unit: .metric), "12 reps")
        XCTAssertEqual(WorkoutFocus.loggedDescription(weightKg: 0, reps: 0, heldSeconds: 45, tracksTime: true, unit: .metric), "45s")
        XCTAssertEqual(WorkoutFocus.loggedDescription(weightKg: 60, reps: 8, heldSeconds: 0, tracksTime: false, unit: .metric), "60 kg × 8")
    }

    // MARK: - View model: active exercise

    func testStartsOnTheFirstExerciseAndAdvancesAfterItsLastSet() async {
        let vm = makeVM(twoStraightExercises())
        XCTAssertEqual(vm.activeBlockIndex, 0)
        XCTAssertEqual(vm.currentSetRef, WorkoutFocus.SetRef(logIndex: 0, setIndex: 0))

        for set in vm.session.exerciseLogs[0].sets.indices {
            XCTAssertEqual(vm.activeBlockIndex, 0)
            await complete(vm, log: 0, set: set)
        }

        XCTAssertEqual(vm.activeBlockIndex, 1, "the next unfinished exercise opens by itself")
        XCTAssertEqual(vm.activeExerciseLogId, vm.session.exerciseLogs[1].id)
        XCTAssertEqual(vm.currentSetRef, WorkoutFocus.SetRef(logIndex: 1, setIndex: 0))
    }

    func testTappingAFinishedExerciseReopensItWithoutACurrentSet() async {
        let vm = makeVM(twoStraightExercises())
        for set in vm.session.exerciseLogs[0].sets.indices {
            await complete(vm, log: 0, set: set)
        }
        vm.activateBlock(at: 0)
        XCTAssertEqual(vm.activeBlockIndex, 0)
        XCTAssertNil(vm.currentSetRef)

        // Adding a set to the reopened exercise makes it current again.
        vm.addSet(exerciseLogIndex: 0)
        XCTAssertEqual(vm.currentSetRef?.logIndex, 0)
        XCTAssertEqual(vm.currentSetRef?.setIndex, vm.session.exerciseLogs[0].sets.count - 1)
    }

    func testJumpingAheadThenFinishingWrapsBackToTheSkippedExercise() async {
        let vm = makeVM(twoStraightExercises())
        vm.activateBlock(at: 1)
        for set in vm.session.exerciseLogs[1].sets.indices {
            await complete(vm, log: 1, set: set)
        }
        XCTAssertEqual(vm.activeBlockIndex, 0)
    }

    func testSelectingAnOpenSetMakesItCurrent() {
        let vm = makeVM(twoStraightExercises())
        vm.selectSet(exerciseLogIndex: 0, setIndex: 3)
        XCTAssertEqual(vm.currentSetRef, WorkoutFocus.SetRef(logIndex: 0, setIndex: 3))
    }

    func testSupersetCompleteSetAlternatesBetweenExercises() async {
        let vm = makeVM(superset())
        XCTAssertEqual(vm.exerciseBlocks.count, 1)
        XCTAssertEqual(vm.positionLabel(forLogIndex: 1), "Superset · B of 2")
        XCTAssertEqual(vm.currentSetRef, WorkoutFocus.SetRef(logIndex: 0, setIndex: 0))
        await complete(vm, log: 0, set: 0)
        XCTAssertEqual(vm.currentSetRef, WorkoutFocus.SetRef(logIndex: 1, setIndex: 0))
        await complete(vm, log: 1, set: 0)
        XCTAssertEqual(vm.currentSetRef, WorkoutFocus.SetRef(logIndex: 0, setIndex: 1))
    }

    func testPositionLabelForStraightExercises() {
        let vm = makeVM(twoStraightExercises())
        XCTAssertEqual(vm.positionLabel(forLogIndex: 1), "Exercise 2 of 2")
    }

    // MARK: - Steppers

    func testWeightStepperMovesFivePoundsOrTwoAndAHalfKilos() {
        let vm = makeVM(superset())
        let id = vm.session.exerciseLogs[0].sets[0].id
        vm.unitSystem = .imperial
        vm.stepWeight(exerciseLogIndex: 0, setIndex: 0, direction: 1)
        vm.stepWeight(exerciseLogIndex: 0, setIndex: 0, direction: 1)
        XCTAssertEqual(vm.setInputs[id]?.weight, "10")
        vm.stepWeight(exerciseLogIndex: 0, setIndex: 0, direction: -1)
        XCTAssertEqual(vm.setInputs[id]?.weight, "5")

        let metric = makeVM(superset())
        let metricId = metric.session.exerciseLogs[0].sets[0].id
        metric.unitSystem = .metric
        metric.stepWeight(exerciseLogIndex: 0, setIndex: 0, direction: 1)
        XCTAssertEqual(metric.setInputs[metricId]?.weight, "2.5")
        metric.stepWeight(exerciseLogIndex: 0, setIndex: 0, direction: -1)
        XCTAssertEqual(metric.setInputs[metricId]?.weight, "", "stepping to zero hands the field back to the ghost")
    }

    func testPoundStepperMovesAnOddWeightOntoTheGrid() {
        XCTAssertEqual(WorkoutFocus.stepped(371.2, direction: 1, step: 5, unit: .imperial), 375)
        XCTAssertEqual(WorkoutFocus.stepped(371.2, direction: -1, step: 5, unit: .imperial), 370)
        XCTAssertEqual(WorkoutFocus.stepped(135, direction: 1, step: 10, unit: .imperial), 145)
        XCTAssertEqual(WorkoutFocus.stepped(61, direction: 1, step: 2.5, unit: .metric), 63.5)
    }

    func testWeightStepperStartsFromTheSuggestion() {
        let vm = makeVM(superset())
        vm.unitSystem = .imperial
        let id = vm.session.exerciseLogs[0].sets[0].id
        vm.suggestedSetInputs[id] = SetInput(weight: "135")
        vm.stepWeight(exerciseLogIndex: 0, setIndex: 0, direction: 1)
        XCTAssertEqual(vm.setInputs[id]?.weight, "140")
        XCTAssertEqual(vm.suggestedSetInputs[id]?.weight, "135", "the ghost layer is never written")
    }

    func testRepStepperStartsFromThePlanTargetAndNeverGoesBelowOne() {
        let vm = makeVM(superset())
        let id = vm.session.exerciseLogs[0].sets[0].id
        vm.stepReps(exerciseLogIndex: 0, setIndex: 0, direction: 1)
        XCTAssertEqual(vm.setInputs[id]?.reps, "9", "repsMin 8 + 1")
        vm.setInputs[id]?.reps = "1"
        vm.stepReps(exerciseLogIndex: 0, setIndex: 0, direction: -1)
        XCTAssertEqual(vm.setInputs[id]?.reps, "1")
    }

    func testHintReadsEditedOnceTheLifterChangesANumber() {
        let vm = makeVM(superset())
        XCTAssertNotEqual(vm.setHint(exerciseLogIndex: 0, setIndex: 0), "Edited")
        vm.stepReps(exerciseLogIndex: 0, setIndex: 0, direction: 1)
        XCTAssertEqual(vm.setHint(exerciseLogIndex: 0, setIndex: 0), "Edited")
    }

    // MARK: - RPE

    func testRPEIsDroppedWhileLoggingIsOff() async {
        let vm = makeVM(superset())
        XCTAssertFalse(vm.logsRPE, "Log RPE is off by default")
        let id = vm.session.exerciseLogs[0].sets[0].id
        vm.setInputs[id] = SetInput(weight: "", reps: "", rpe: "8")
        await complete(vm, log: 0, set: 0)
        XCTAssertNil(vm.session.exerciseLogs[0].sets[0].rpe)
    }

    func testRPEIsSavedWhenLoggingIsOn() async {
        let vm = makeVM(superset())
        vm.logsRPE = true
        vm.setRPE(9, exerciseLogIndex: 0, setIndex: 0)
        await complete(vm, log: 0, set: 0)
        XCTAssertEqual(vm.session.exerciseLogs[0].sets[0].rpe, 9)

        // Tapping the selected value again clears it.
        vm.setRPE(7, exerciseLogIndex: 1, setIndex: 0)
        vm.setRPE(7, exerciseLogIndex: 1, setIndex: 0)
        XCTAssertEqual(vm.setInputs[vm.session.exerciseLogs[1].sets[0].id]?.rpe, "")
    }

    // MARK: - Coach feedback

    func testCoachLinesForWarmUpsWorkingSetsAndTheFinishedExercise() async {
        let vm = makeVM(twoStraightExercises())
        let sets = vm.session.exerciseLogs[0].sets
        XCTAssertEqual(sets.map(\.setType), [.warmUp, .warmUp, .working, .working, .working])

        await complete(vm, log: 0, set: 0, weight: "45", reps: "8")
        XCTAssertNil(vm.coachMessage, "no line until the warm-ups are done")
        await complete(vm, log: 0, set: 1, weight: "65", reps: "5")
        XCTAssertEqual(vm.coachMessage, CoachVoice.warmUpDone(seed: vm.session.id + sets[1].id))

        await complete(vm, log: 0, set: 2, reps: "10")
        let top = vm.session.exerciseLogs[0].sets[2]
        let logged = WorkoutFocus.loggedDescription(weightKg: top.weightKg, reps: 10, heldSeconds: 0, tracksTime: false, unit: vm.unitSystem)
        XCTAssertEqual(vm.coachMessage, CoachVoice.afterSet(.topOfRange, logged: logged, seed: vm.session.id + top.id))

        await complete(vm, log: 0, set: 3, reps: "6")
        let low = vm.session.exerciseLogs[0].sets[3]
        let lowLogged = WorkoutFocus.loggedDescription(weightKg: low.weightKg, reps: 6, heldSeconds: 0, tracksTime: false, unit: vm.unitSystem)
        XCTAssertEqual(vm.coachMessage, CoachVoice.afterSet(.belowRange, logged: lowLogged, seed: vm.session.id + low.id))

        await complete(vm, log: 0, set: 4, reps: "9")
        XCTAssertEqual(
            vm.coachMessage,
            CoachVoice.exerciseFinished(exercise: vm.session.exerciseLogs[0].exerciseName, allSetsHit: false,
                                        seed: vm.session.id + sets[4].id),
            "one set missed the floor, so no clean sweep"
        )
    }

    func testGoingHeavierThanTheSuggestionIsNeverAMiss() async {
        let vm = makeVM(twoStraightExercises())
        let sets = vm.session.exerciseLogs[0].sets
        // The screen suggested 135 lb for 8-10 on every working set.
        for set in sets where set.setType == .working {
            vm.suggestedSetInputs[set.id] = SetInput(weight: "135", reps: "", rpe: "")
        }
        await complete(vm, log: 0, set: 0, weight: "65", reps: "8")
        await complete(vm, log: 0, set: 1, weight: "95", reps: "5")

        let planned = UnitConversionService.convertToKg(135, from: .imperial).asWeight(unit: .imperial)
        func logged(_ set: SetLog) -> String {
            WorkoutFocus.loggedDescription(weightKg: set.weightKg, reps: set.reps, heldSeconds: 0,
                                           tracksTime: false, unit: vm.unitSystem)
        }

        await complete(vm, log: 0, set: 2, weight: "155", reps: "7")
        var set = vm.session.exerciseLogs[0].sets[2]
        XCTAssertEqual(vm.setResult(exerciseLogIndex: 0, setIndex: 2), .heavierSolid)
        XCTAssertEqual(vm.coachMessage, CoachVoice.afterSet(
            .heavierSolid, logged: logged(set), planned: planned, seed: vm.session.id + set.id))

        await complete(vm, log: 0, set: 3, weight: "145", reps: "3")
        set = vm.session.exerciseLogs[0].sets[3]
        XCTAssertEqual(vm.coachMessage, CoachVoice.afterSet(
            .heavierShort, logged: logged(set), planned: planned, seed: vm.session.id + set.id))
        XCTAssertTrue(vm.coachMessage?.contains("135") == true, "a short heavier set names the planned weight")

        // Accepting the ghost weight is judged on reps, as before.
        let id = sets[4].id
        vm.setInputs[id] = SetInput(weight: "", reps: "9", rpe: "")
        await vm.completeSet(exerciseLogIndex: 0, setIndex: 4)
        XCTAssertEqual(vm.session.exerciseLogs[0].sets[4].weightKg, UnitConversionService.convertToKg(135, from: .imperial), accuracy: 0.001)
        XCTAssertEqual(vm.setResult(exerciseLogIndex: 0, setIndex: 4), .inRange)
        XCTAssertEqual(
            vm.coachMessage,
            CoachVoice.exerciseFinished(exercise: vm.session.exerciseLogs[0].exerciseName, allSetsHit: false,
                                        seed: vm.session.id + id),
            "the heavier set came up short, so no clean sweep"
        )
    }

    func testHeavierSetsInRangeCountTowardAFullExercise() async {
        let vm = makeVM(twoStraightExercises())
        let sets = vm.session.exerciseLogs[0].sets
        for set in sets where set.setType == .working {
            vm.suggestedSetInputs[set.id] = SetInput(weight: "135", reps: "", rpe: "")
        }
        await complete(vm, log: 0, set: 0, weight: "65", reps: "8")
        await complete(vm, log: 0, set: 1, weight: "95", reps: "5")
        await complete(vm, log: 0, set: 2, weight: "150", reps: "9")
        await complete(vm, log: 0, set: 3, weight: "135", reps: "10")
        await complete(vm, log: 0, set: 4, weight: "140", reps: "8")
        XCTAssertEqual(
            vm.coachMessage,
            CoachVoice.exerciseFinished(exercise: vm.session.exerciseLogs[0].exerciseName, allSetsHit: true,
                                        seed: vm.session.id + sets[4].id)
        )
    }

    func testAHeavierSetUnderTheFloorIsNotACleanSweep() async {
        // 155 × 7 on 8-10 is credited on its own, but progression holds for
        // the missed floor, so the finish line must not say every set hit.
        let vm = makeVM(twoStraightExercises())
        let sets = vm.session.exerciseLogs[0].sets
        for set in sets where set.setType == .working {
            vm.suggestedSetInputs[set.id] = SetInput(weight: "135", reps: "", rpe: "")
        }
        await complete(vm, log: 0, set: 0, weight: "65", reps: "8")
        await complete(vm, log: 0, set: 1, weight: "95", reps: "5")
        await complete(vm, log: 0, set: 2, weight: "155", reps: "7")
        await complete(vm, log: 0, set: 3, weight: "135", reps: "10")
        await complete(vm, log: 0, set: 4, weight: "135", reps: "9")
        XCTAssertEqual(
            vm.coachMessage,
            CoachVoice.exerciseFinished(exercise: vm.session.exerciseLogs[0].exerciseName, allSetsHit: false,
                                        seed: vm.session.id + sets[4].id)
        )
    }

    func testAPersonalRecordOutranksTheSetLine() async {
        let progress = FakeProgressService()
        progress.prTypesToDetect = [.weight]
        let vm = makeVM(superset(), progress: progress)
        await complete(vm, log: 0, set: 0, reps: "10")
        let set = vm.session.exerciseLogs[0].sets[0]
        let record = WorkoutFocus.loggedDescription(weightKg: set.weightKg, reps: 10, heldSeconds: 0, tracksTime: false, unit: vm.unitSystem)
        XCTAssertEqual(
            vm.coachMessage,
            CoachVoice.personalRecord(exercise: vm.session.exerciseLogs[0].exerciseName, record: record,
                                      seed: vm.session.id + set.id + "pr")
        )
    }
}
