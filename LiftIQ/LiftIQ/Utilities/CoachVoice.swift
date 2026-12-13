import Foundation

/// The coach's fixed lines: sets, weights and workout moments, filled in on
/// the device from the progression engine's result so they are instant and
/// predictable. Longer reads (check-in, block review, program changes) come
/// from the backend and follow the same rules.
///
/// Voice rules (Hexbar spec, "Coach voice"): lead with the fact, then the
/// verdict. Short sentences, two or three at most. Say why a number changed.
/// One joke at most, never at the lifter's expense. A miss is information.
/// No exclamation marks, no emoji, no hype words. Never "AI", "algorithm"
/// or "generated".
///
/// `**…**` marks key numbers; `CoachText` renders them accent bold.
///
/// Each moment has several variants so lines don't repeat every session.
/// The choice is deterministic for a given `seed` (use the session id plus
/// whatever identifies the moment), so a redraw never changes the line.
enum CoachVoice {

    // MARK: Moments

    /// Weight goes up today. `previous` is what earned it, e.g. "3 × 10 at 135".
    static func weightUp(exercise: String, earnedWith previous: String, newWeight: String, seed: String) -> String {
        pick([
            "\(exercise) earned a bump. \(previous) last time, so today it's **\(newWeight)**. You've carried heavier groceries.",
            "\(previous) last time. That's the top of the range, so \(exercise) goes to **\(newWeight)** today.",
            "\(exercise) moves up to **\(newWeight)**. You did \(previous) last time. The plates noticed.",
            "Up to **\(newWeight)** on \(exercise). \(previous) last session says you're ready.",
        ], seed: seed)
    }

    /// Before an exercise that holds its weight. `lastTime` e.g. "45 × 9, 8, 8".
    static func beforeExercise(lastTime: String, targetReps: Int, seed: String) -> String {
        pick([
            "Last time \(lastTime). Same weight. Go hunting for the **\(targetReps)s**.",
            "Last time \(lastTime). Same weight today. Chase **\(targetReps)** on the first set.",
            "\(lastTime) last time. Weight stays. **\(targetReps)** clean reps moves it up.",
        ], seed: seed)
    }

    /// First time doing this exercise in this slot.
    static func firstTime(targetReps: String, seed: String) -> String {
        pick([
            "First time here. Pick a weight you could do for **\(targetReps)** with two reps to spare.",
            "New one. Start lighter than your ego wants. Aim for **\(targetReps)**.",
            "No history yet. Find a weight that makes **\(targetReps)** honest, then we build from there.",
        ], seed: seed)
    }

    enum SetResult {
        case aboveRange
        case topOfRange
        case inRange
        case belowRange
    }

    /// Feedback after a working set. `logged` e.g. "140 lb × 10".
    static func afterSet(_ result: SetResult, logged: String, seed: String) -> String {
        switch result {
        case .aboveRange, .topOfRange:
            return pick([
                "**\(logged)**. Top of the range. The bar never stood a chance.",
                "**\(logged)**. Top of the range. That's how weight goes up.",
                "**\(logged)**. Maxed the range. Noted for next time.",
            ], seed: seed)
        case .inRange:
            return pick([
                "**\(logged)**. Right in the window. Bank it.",
                "**\(logged)**. In range. Keep it moving.",
                "**\(logged)**. Solid. That counts.",
            ], seed: seed)
        case .belowRange:
            return pick([
                "**\(logged)**. Heavy day. This weight holds next time, and that is fine.",
                "**\(logged)**. Short of the range. We hold here and try again.",
                "**\(logged)**. Under target. That's information, not a verdict.",
            ], seed: seed)
        }
    }

    /// A personal record. `record` e.g. "140 lb × 10" or "45s hold".
    static func personalRecord(exercise: String, record: String, seed: String) -> String {
        pick([
            "**\(record)** on \(exercise). New personal best. Write that down.",
            "New best on \(exercise): **\(record)**. Nobody saw that coming except me.",
            "\(exercise), **\(record)**. That's a record. Quietly impressive.",
        ], seed: seed)
    }

    static func warmUpDone(seed: String) -> String {
        pick([
            "Warm-up done. Now the real ones.",
            "Warm-up's in. Time to work.",
            "That was the appetizer.",
        ], seed: seed)
    }

    static func exerciseFinished(exercise: String, allSetsHit: Bool, seed: String) -> String {
        if allSetsHit {
            return pick([
                "\(exercise) is in the books. Clean sweep.",
                "\(exercise): done, every set on target.",
                "\(exercise) finished. Nothing left on the table.",
            ], seed: seed)
        }
        return pick([
            "\(exercise) is in the books.",
            "\(exercise) done. On to the next one.",
            "That's \(exercise). Moving on.",
        ], seed: seed)
    }

    /// Celebration headline, e.g. "UPPER BODY: HANDLED." The view uppercases it.
    static func completeHeadline(workoutName: String, seed: String) -> String {
        pick([
            "\(workoutName): handled.",
            "\(workoutName): done.",
            "\(workoutName): in the books.",
            "\(workoutName): taken care of.",
        ], seed: seed)
    }

    static func earlyFinishHeadline() -> String { "Called it early." }

    /// Sign-off after a full workout. `nextSession` e.g. "Lower Body A is Tuesday".
    static func workoutComplete(highlight: String?, nextSession: String?, seed: String) -> String {
        let close = pick(["Go eat something.", "Hydrate. Eat. Sleep.", "Go recover like you mean it."], seed: seed + "close")
        return [highlight, close, nextSession.map { "\($0)." }]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    static func finishedEarly(setsDone: Int, seed: String) -> String {
        let sets = setsDone == 1 ? "1 set is 1 more" : "\(setsDone) sets is \(setsDone) more"
        return pick([
            "\(sets) than the couch got. Some days are like that.",
            "\(sets) than zero. Showing up counts.",
            "Short one today. \(sets) than nothing, and the next one's still on.",
        ], seed: seed)
    }

    static func sessionRanLong() -> String {
        "Looks like this ran long. Finish will end it at your last set."
    }

    // MARK: Variant choice

    /// Stable across launches (unlike `hashValue`, which is seeded per process).
    static func pick(_ options: [String], seed: String) -> String {
        precondition(!options.isEmpty)
        var hash: UInt64 = 5381
        for byte in seed.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return options[Int(hash % UInt64(options.count))]
    }
}
