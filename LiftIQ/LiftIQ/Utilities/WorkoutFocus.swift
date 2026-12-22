import Foundation

/// Device-local workout preferences (not synced to the profile).
enum WorkoutPreferences {
    /// "Log RPE": off by default. When on, the current-set panel offers an
    /// optional 6-10 row; when off, completed sets carry no RPE.
    static let logRPEKey = "hexbar_log_rpe"
    static let rpeOptions = [6, 7, 8, 9, 10]
}

/// Pure rules behind focused workout mode: which exercise (or superset
/// group) is active, which set is current, what the steppers do and which
/// coach line a completed set earns. The view model holds the state; this
/// only computes, so every rule is unit-testable without a view.
enum WorkoutFocus {
    typealias SetRef = WorkoutActivityStateBuilder.SetRef

    /// One unit of the focused layout: a single exercise, or the exercises
    /// of a superset/triset/circuit that share the active area.
    struct Block: Equatable {
        /// Index into the template's groups; nil for a log the group map
        /// doesn't know (a resumed session that outlived its template).
        let groupIndex: Int?
        /// Log indices in render order.
        let logIndices: [Int]
        /// True for a multi-exercise superset-type group: its sets go round
        /// by round, alternating between the exercises.
        let isGrouped: Bool
    }

    // MARK: - Blocks

    /// Splits the session into blocks in log order. Straight groups that hold
    /// several exercises become one block per exercise (they're done one
    /// after another); superset-type groups stay together.
    static func blocks(logCount: Int, groupMap: [Int: Int], groups: [ExerciseGroup]) -> [Block] {
        var result: [Block] = []
        var seenGroups = Set<Int>()
        for logIndex in 0..<max(0, logCount) {
            guard let groupIndex = groupMap[logIndex] else {
                result.append(Block(groupIndex: nil, logIndices: [logIndex], isGrouped: false))
                continue
            }
            let groupType = groupIndex < groups.count ? groups[groupIndex].groupType : .straight
            if groupType == .straight {
                result.append(Block(groupIndex: groupIndex, logIndices: [logIndex], isGrouped: false))
                continue
            }
            guard !seenGroups.contains(groupIndex) else { continue }
            seenGroups.insert(groupIndex)
            let members = groupMap
                .filter { $0.value == groupIndex && $0.key < logCount }
                .map(\.key)
                .sorted()
            result.append(Block(groupIndex: groupIndex, logIndices: members, isGrouped: members.count > 1))
        }
        return result
    }

    static func isFinished(_ log: ExerciseLog, completed: Set<String>) -> Bool {
        log.sets.allSatisfy { completed.contains($0.id) }
    }

    static func isFinished(_ block: Block, logs: [ExerciseLog], completed: Set<String>) -> Bool {
        block.logIndices.allSatisfy { index in
            !logs.indices.contains(index) || isFinished(logs[index], completed: completed)
        }
    }

    /// The block on screen: the one holding the pinned log (the lifter
    /// tapped it, or auto-advance picked it), else the first unfinished
    /// block. Nil when every set is done and nothing is pinned.
    static func activeBlockIndex(
        blocks: [Block],
        logs: [ExerciseLog],
        completed: Set<String>,
        pinnedLogId: String?
    ) -> Int? {
        if let pinnedLogId,
           let pinned = blocks.firstIndex(where: { block in
               block.logIndices.contains { logs.indices.contains($0) && logs[$0].id == pinnedLogId }
           }) {
            return pinned
        }
        return blocks.firstIndex { !isFinished($0, logs: logs, completed: completed) }
    }

    /// The next unfinished block after `index`, wrapping round to earlier
    /// ones the lifter skipped. Nil when everything is done.
    static func nextUnfinishedBlockIndex(
        after index: Int,
        blocks: [Block],
        logs: [ExerciseLog],
        completed: Set<String>
    ) -> Int? {
        let count = blocks.count
        guard count > 0 else { return nil }
        let start = min(max(index, 0), count - 1)
        for offset in 1...count {
            let candidate = (start + offset) % count
            if !isFinished(blocks[candidate], logs: logs, completed: completed) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Current set

    /// The block's sets in gym-floor order. Straight: set by set. Grouped:
    /// round by round within each set type (warm-ups, working, drop,
    /// failure), pairing by position inside the type exactly as
    /// `restDuration(forExerciseLogIndex:setIndex:)` does.
    static func orderedSets(in block: Block, logs: [ExerciseLog]) -> [SetRef] {
        let members = block.logIndices.filter { logs.indices.contains($0) }
        guard block.isGrouped, members.count > 1 else {
            return members.flatMap { logIndex in
                logs[logIndex].sets.indices.map { SetRef(logIndex: logIndex, setIndex: $0) }
            }
        }
        var ordered: [SetRef] = []
        for setType in [SetType.warmUp, .working, .dropSet, .failureSet] {
            let perLog: [(logIndex: Int, setIndices: [Int])] = members.map { logIndex in
                (logIndex, logs[logIndex].sets.indices.filter { logs[logIndex].sets[$0].setType == setType })
            }
            let rounds = perLog.map(\.setIndices.count).max() ?? 0
            for round in 0..<rounds {
                for entry in perLog where round < entry.setIndices.count {
                    ordered.append(SetRef(logIndex: entry.logIndex, setIndex: entry.setIndices[round]))
                }
            }
        }
        return ordered
    }

    /// The set the panel is for: the lifter's pick when it is still open,
    /// else the first open set in gym-floor order (which alternates between
    /// the exercises of a superset). Nil when the block is finished.
    static func currentSet(
        in block: Block,
        logs: [ExerciseLog],
        completed: Set<String>,
        preferredSetId: String?
    ) -> SetRef? {
        let ordered = orderedSets(in: block, logs: logs)
        func id(_ ref: SetRef) -> String { logs[ref.logIndex].sets[ref.setIndex].id }
        if let preferredSetId, !completed.contains(preferredSetId),
           let preferred = ordered.first(where: { id($0) == preferredSetId }) {
            return preferred
        }
        return ordered.first { !completed.contains(id($0)) }
    }

    // MARK: - Steppers

    /// One weight tap: the lifter's saved increment for this equipment, as
    /// the nearest plate-realistic step in the display unit (5 lb / 2.5 kg
    /// with the defaults).
    static func weightStep(incrementKg: Double, unit: UnitSystem) -> Double {
        WeightIncrements.displayStep(incrementKg, unit: unit)
    }

    static let repStep = 1
    static let holdStepSeconds = 5

    /// Steps a displayed value, never below zero.
    static func stepped(_ value: Double, by delta: Double) -> Double {
        max(0, value + delta)
    }

    /// One stepper tap. In lb an off-grid value goes to the next loadable
    /// weight in that direction (371.2 up is 375, down is 370) instead of
    /// carrying its offset along.
    static func stepped(_ value: Double, direction: Int, step: Double, unit: UnitSystem) -> Double {
        let grid = min(step, 5)
        let onGrid = (value / grid).rounded() * grid
        guard unit == .imperial, abs(value - onGrid) > 0.001 else {
            return stepped(value, by: Double(direction) * step)
        }
        let nearest = (value / grid).rounded(direction > 0 ? .up : .down) * grid
        return max(0, nearest + Double(direction) * (step - grid))
    }

    // MARK: - Coach feedback

    /// Where a set landed against its prescription (reps, or seconds for a
    /// hold), and against the weight the screen suggested.
    ///
    /// Reps alone can't judge a set: 155 lb × 7 when 135 lb × 8-12 was
    /// planned is harder than the plan, not a miss. With `loggedKg` and
    /// `plannedKg` (the ghost weight shown; 0 for unloaded work) a heavier
    /// set is graded on the work done — Epley for reps, load × time for a
    /// hold — and a lighter set past the range is expected, not "too easy".
    /// Without a planned weight (first time on a lift) only the range counts.
    static func setResult(
        value: Int,
        min low: Int,
        max high: Int,
        loggedKg: Double? = nil,
        plannedKg: Double? = nil,
        tracksTime: Bool = false
    ) -> CoachVoice.SetResult {
        let top = max(low, high)
        let byRange: CoachVoice.SetResult
        if value > top { byRange = .aboveRange }
        else if value == top { byRange = .topOfRange }
        else if value >= low { byRange = .inRange }
        else { byRange = .belowRange }

        guard let loggedKg, let plannedKg else { return byRange }
        // Display rounding (lb ↔ kg) must not read as a different weight.
        let tolerance = 0.25
        if loggedKg > plannedKg + tolerance {
            if value >= low { return .heavierHit }
            // Added load on a bodyweight movement: no way to weigh it
            // against the body, and fewer reps is the expected trade.
            guard plannedKg > 0 else { return .heavierSolid }
            let done: Double
            let asked: Double
            if tracksTime {
                done = loggedKg * Double(value)
                asked = plannedKg * Double(low)
            } else {
                done = Epley.estimated1RM(weight: loggedKg, reps: value)
                asked = Epley.estimated1RM(weight: plannedKg, reps: low)
            }
            // A rep is ~3% of e1RM; one rep of slack keeps an honest
            // heavier set from reading as short.
            return done >= asked * 0.97 ? .heavierSolid : .heavierShort
        }
        if loggedKg < plannedKg - tolerance, byRange == .aboveRange {
            return .lighterAboveRange
        }
        return byRange
    }

    /// Results that met the rep floor (for "every set hit"). A heavier set
    /// under the floor is credited on its own, but it isn't "on target":
    /// `ProgressionService` holds when a top-weight set misses the floor, so
    /// a clean-sweep line there would contradict next session's number.
    static func isOnTarget(_ result: CoachVoice.SetResult) -> Bool {
        switch result {
        case .aboveRange, .topOfRange, .inRange, .heavierHit, .lighterAboveRange:
            return true
        case .belowRange, .heavierSolid, .heavierShort:
            return false
        }
    }

    /// "140 lb × 10", "12 reps", "45s", "40 kg × 45s".
    static func loggedDescription(
        weightKg: Double,
        reps: Int,
        heldSeconds: Int,
        tracksTime: Bool,
        unit: UnitSystem
    ) -> String {
        let work = tracksTime ? Formatters.holdString(from: heldSeconds) : "\(reps)"
        guard weightKg > 0 else {
            return tracksTime ? work : "\(reps) reps"
        }
        return "\(weightKg.asWeight(unit: unit)) × \(work)"
    }
}
