import Foundation

/// Derives what the Live Activity shows from the session as the view model
/// holds it. Pure so the ordering rules — the part that can go wrong — are
/// unit-testable without ActivityKit. Which set is current comes from
/// `WorkoutFocus`, the same rules the workout screen uses, so the banner
/// shows the exercise on screen, not the plan's next one.
enum WorkoutActivityStateBuilder {
    struct SetRef: Equatable {
        let logIndex: Int
        let setIndex: Int
    }

    /// The set the banner shows and the one after it, following the
    /// workout screen rather than the plan: the lifter often goes out of
    /// order because a station is taken. `current` is the screen's current
    /// set (`WorkoutFocus`: the pinned exercise, the lifter's picked set,
    /// else gym-floor order). When the pinned exercise is already finished
    /// (reopened to check it), the banner moves on to the next unfinished
    /// one. `next` is the next open set of the same block, else the first
    /// open set of the block the screen would auto-advance to (the next
    /// unfinished one after it, wrapping round to skipped ones).
    static func currentAndNext(
        session: WorkoutSession,
        groupMap: [Int: Int],
        groups: [ExerciseGroup],
        completedSetIds: Set<String>,
        pinnedLogId: String? = nil,
        preferredSetId: String? = nil
    ) -> (current: SetRef?, next: SetRef?) {
        let logs = session.exerciseLogs
        let blocks = WorkoutFocus.blocks(logCount: logs.count, groupMap: groupMap, groups: groups)
        guard var blockIndex = WorkoutFocus.activeBlockIndex(
            blocks: blocks, logs: logs, completed: completedSetIds, pinnedLogId: pinnedLogId
        ) else { return (nil, nil) }

        var shown = WorkoutFocus.currentSet(
            in: blocks[blockIndex], logs: logs, completed: completedSetIds, preferredSetId: preferredSetId
        )
        if shown == nil {
            guard let following = WorkoutFocus.nextUnfinishedBlockIndex(
                after: blockIndex, blocks: blocks, logs: logs, completed: completedSetIds
            ) else { return (nil, nil) }
            blockIndex = following
            shown = WorkoutFocus.currentSet(
                in: blocks[blockIndex], logs: logs, completed: completedSetIds, preferredSetId: nil
            )
        }
        guard let current = shown else { return (nil, nil) }

        // Treat the current set as done to find what follows it.
        var afterCurrent = completedSetIds
        afterCurrent.insert(logs[current.logIndex].sets[current.setIndex].id)
        if let sameBlock = WorkoutFocus.currentSet(
            in: blocks[blockIndex], logs: logs, completed: afterCurrent, preferredSetId: nil
        ) {
            return (current, sameBlock)
        }
        guard let nextBlock = WorkoutFocus.nextUnfinishedBlockIndex(
            after: blockIndex, blocks: blocks, logs: logs, completed: afterCurrent
        ) else { return (current, nil) }
        let next = WorkoutFocus.currentSet(
            in: blocks[nextBlock], logs: logs, completed: afterCurrent, preferredSetId: nil
        )
        return (current, next)
    }

    static func contentState(
        session: WorkoutSession,
        completedSetIds: Set<String>,
        groupMap: [Int: Int],
        groups: [ExerciseGroup],
        setInputs: [String: SetInput],
        suggestedSetInputs: [String: SetInput],
        unitSystem: UnitSystem,
        restEndDate: Date?,
        restTotalSeconds: Int?,
        pinnedLogId: String? = nil,
        preferredSetId: String? = nil
    ) -> WorkoutActivityAttributes.ContentState {
        let (current, next) = currentAndNext(
            session: session,
            groupMap: groupMap,
            groups: groups,
            completedSetIds: completedSetIds,
            pinnedLogId: pinnedLogId,
            preferredSetId: preferredSetId
        )
        let totalSets = session.exerciseLogs.reduce(0) { $0 + $1.sets.count }
        let completed = session.exerciseLogs.flatMap(\.sets).filter { completedSetIds.contains($0.id) }.count
        let rest: (Date?, Int?) = restEndDate.map { ($0, restTotalSeconds) } ?? (nil, nil)

        guard let current else {
            return WorkoutActivityAttributes.ContentState(
                exerciseName: "All sets done",
                setLabel: "Nice work. Tap Finish in Hexbar to save it.",
                nextUpLabel: nil,
                completedSets: completed,
                totalSets: totalSets,
                restEndDate: rest.0,
                restTotalSeconds: rest.1
            )
        }

        let log = session.exerciseLogs[current.logIndex]
        let unit = UnitConversionService.weightLabel(for: unitSystem)
        var nextLabel: String?
        var nextTitle: String?
        var nextWeight: String?
        if let nextRef = next {
            let nextLog = session.exerciseLogs[nextRef.logIndex]
            nextWeight = weightNumber(
                setId: nextLog.sets[nextRef.setIndex].id, setInputs: setInputs, suggested: suggestedSetInputs
            )
            if nextRef.logIndex == current.logIndex {
                var label = "Next: \(setName(in: nextLog, setIndex: nextRef.setIndex))"
                if let nextWeight { label += " · \(nextWeight) \(unit)" }
                nextLabel = label
                nextTitle = "\(nextLog.exerciseName) · \(shortSetName(in: nextLog, setIndex: nextRef.setIndex))"
            } else {
                nextLabel = "Next: \(nextLog.exerciseName)"
                nextTitle = nextLog.exerciseName
            }
        }

        let detail = setDetail(
            log: log, setIndex: current.setIndex, groups: groups,
            setInputs: setInputs, suggested: suggestedSetInputs
        )
        let weight = weightNumber(
            setId: log.sets[current.setIndex].id, setInputs: setInputs, suggested: suggestedSetInputs
        )

        return WorkoutActivityAttributes.ContentState(
            exerciseName: log.exerciseName,
            setLabel: weight.map { "\(detail) · \($0) \(unit)" } ?? detail,
            nextUpLabel: nextLabel,
            completedSets: completed,
            totalSets: totalSets,
            restEndDate: rest.0,
            restTotalSeconds: rest.1,
            setDetail: detail,
            weightValue: weight,
            weightUnit: unit,
            nextTitle: nextTitle,
            nextWeightValue: nextWeight
        )
    }

    // MARK: - Labels

    /// "Set 2 of 3" / "Warm-up 1 of 2", counting within the set's type.
    static func setName(in log: ExerciseLog, setIndex: Int) -> String {
        let set = log.sets[setIndex]
        let sameType = log.sets.indices.filter { log.sets[$0].setType == set.setType }
        let position = (sameType.firstIndex(of: setIndex) ?? 0) + 1
        let prefix = set.setType == .warmUp ? "Warm-up" : "Set"
        return "\(prefix) \(position) of \(sameType.count)"
    }

    /// "Set 3" / "Warm-up 2": `setName` without the count, for "Up next".
    static func shortSetName(in log: ExerciseLog, setIndex: Int) -> String {
        let set = log.sets[setIndex]
        let sameType = log.sets.indices.filter { log.sets[$0].setType == set.setType }
        let position = (sameType.firstIndex(of: setIndex) ?? 0) + 1
        return "\(set.setType == .warmUp ? "Warm-up" : "Set") \(position)"
    }

    /// "Set 2 of 3 · 8-12 reps" — the set and its target, without the weight.
    private static func setDetail(
        log: ExerciseLog,
        setIndex: Int,
        groups: [ExerciseGroup],
        setInputs: [String: SetInput],
        suggested: [String: SetInput]
    ) -> String {
        var parts = [setName(in: log, setIndex: setIndex)]
        let set = log.sets[setIndex]
        // The log's own slot first, so a lift in two slots shows each slot's
        // rep range; else the first slot of the exercise.
        let slots = groups.flatMap(\.exercises)
        let planned = slots.first { $0.id == log.plannedExerciseId }
            ?? slots.first { $0.exerciseId == log.exerciseId }
        // The builder has no catalog, so a timed exercise announces itself
        // through its seconds value: the VM only ever fills `duration` for
        // exercises whose tracking mode is a hold.
        let heldSeconds = max(
            Int(setInputs[set.id]?.duration ?? "") ?? 0,
            Int(suggested[set.id]?.duration ?? "") ?? 0
        )
        if heldSeconds > 0 {
            if set.setType == .working, let planned, planned.repsMin > 0 {
                let hold = HoldPrescription.seconds(for: planned)
                parts.append(hold.min == hold.max
                             ? "\(hold.min)s hold"
                             : "\(hold.min)-\(hold.max)s hold")
            } else {
                parts.append("\(heldSeconds)s hold")
            }
        } else if set.setType == .working, let planned {
            parts.append(planned.repsMin == planned.repsMax ? "\(planned.repsMin) reps" : "\(planned.repsMin)-\(planned.repsMax) reps")
        } else if let reps = Int(setInputs[set.id]?.reps ?? ""), reps > 0 {
            parts.append("\(reps) reps")
        } else if let reps = Int(suggested[set.id]?.reps ?? ""), reps > 0 {
            parts.append("\(reps) reps")
        }
        return parts.joined(separator: " · ")
    }

    /// "185" — typed weight first, then the ghost; both are already display
    /// units. Nil for an unloaded set.
    private static func weightNumber(
        setId: String,
        setInputs: [String: SetInput],
        suggested: [String: SetInput]
    ) -> String? {
        let typed = Double(setInputs[setId]?.weight ?? "") ?? 0
        let ghost = Double(suggested[setId]?.weight ?? "") ?? 0
        let value = typed > 0 ? typed : ghost
        guard value > 0 else { return nil }
        return value.formatted(decimals: 1)
    }
}
