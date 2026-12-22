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

    /// Weight goes up today. `previous` is what earned it, mid-sentence,
    /// e.g. "135 lb × 12, 11, 10" or "the top of the range at 135 lb".
    /// No size jokes: "heavier groceries" reads fine on a 5 lb bench bump
    /// and silly on a 315 lb deadlift.
    static func weightUp(exercise: String, earnedWith previous: String, newWeight: String, seed: String) -> String {
        pick([
            "\(exercise) earned a bump. You hit \(previous) last time, so today it's **\(newWeight)**.",
            "You hit \(previous) last time, so \(exercise) goes to **\(newWeight)** today.",
            "\(exercise) moves up to **\(newWeight)**. You did \(previous) last time. The plates noticed.",
            "Up to **\(newWeight)** on \(exercise). You did \(previous) last session. You're ready.",
        ], seed: seed)
    }

    /// Before an exercise that holds its weight. `lastTime` e.g. "45 × 9, 8, 8".
    static func beforeExercise(lastTime: String, targetReps: Int, seed: String) -> String {
        pick([
            "Last time \(lastTime). Same weight. Go hunting for the **\(targetReps)s**.",
            "Last time \(lastTime). Same weight today. Chase **\(targetReps)** on the first set.",
            "\(lastTime) last time. Weight stays. **\(targetReps)** on your first set, with the rest in range, moves it up.",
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
        /// Heavier than suggested and still at or past the floor.
        case heavierHit
        /// Heavier than suggested, under the floor, but at least as much
        /// work as the plan asked for.
        case heavierSolid
        /// Heavier than suggested, under the floor, and short of the plan's
        /// work (e.g. 145 lb × 3 when 135 lb × 8 was planned).
        case heavierShort
        /// Lighter than suggested and past the top of the range.
        case lighterAboveRange
    }

    /// Feedback after a working set. `logged` e.g. "140 lb × 10";
    /// `planned` is the suggested weight, e.g. "135 lb", used only after a
    /// heavier set that came up short to say what gets the lifter back in the range.
    ///
    /// Warm first: credit the set, then the fact. A short set at the
    /// planned weight is said plainly and kindly; going heavier or past the
    /// range is never treated as a miss. No words that only fit reps, since
    /// holds share these lines.
    static func afterSet(_ result: SetResult, logged: String, planned: String? = nil, seed: String) -> String {
        switch result {
        // Per-set lines talk about this set only. What happens next session
        // depends on every top set (and stalls, and the recent-best floor),
        // so only the suggestion itself may promise it.
        case .aboveRange:
            return pick([
                "**\(logged)**. Past the top of the range. Strong set.",
                "**\(logged)**. More than the plan asked for. Nice work.",
                "**\(logged)**. Over the top of the range. You had plenty left.",
            ], seed: seed)
        case .topOfRange:
            return pick([
                "**\(logged)**. Top of the range. Good set.",
                "**\(logged)**. Right at the top of the range. Nice.",
                "**\(logged)**. Maxed the range. That's the one.",
            ], seed: seed)
        case .inRange:
            return pick([
                "**\(logged)**. Right where it should be.",
                "**\(logged)**. Good set. Keep it rolling.",
                "**\(logged)**. In the range. Nice and steady.",
            ], seed: seed)
        case .belowRange:
            return pick([
                "**\(logged)**. A bit short today. Take your full rest and go again.",
                "**\(logged)**. Tough set. It still counts.",
                "**\(logged)**. Some sets are like that. Get a good breather and go again.",
            ], seed: seed)
        case .heavierHit:
            return pick([
                "**\(logged)**. Heavier than planned and you still hit the range. Nice work.",
                "**\(logged)**. You went up on your own and it held. Good call.",
                "**\(logged)**. More weight and you still got there. Strong set.",
            ], seed: seed)
        case .heavierSolid:
            return pick([
                "**\(logged)**. You went heavier, so a shorter set is fair. Strong set.",
                "**\(logged)**. More weight than planned. That's a good set.",
                "**\(logged)**. Heavier than planned. Good, honest work.",
            ], seed: seed)
        case .heavierShort:
            guard let planned else {
                return "**\(logged)**. Heavier than planned. Good effort."
            }
            return pick([
                "**\(logged)**. Heavier than planned. **\(planned)** gets you back in the range.",
                "**\(logged)**. Good effort at that weight. **\(planned)** is your number for the full range.",
            ], seed: seed)
        case .lighterAboveRange:
            return pick([
                "**\(logged)**. Lighter today, so the extra work makes sense. Good set.",
                "**\(logged)**. Lighter weight, plenty in the tank. Good work.",
            ], seed: seed)
        }
    }

    /// A personal record. `record` e.g. "140 lb × 10" or "45s hold".
    static func personalRecord(exercise: String, record: String, seed: String) -> String {
        pick([
            "New best on \(exercise): **\(record)**. Nice work.",
            "**\(record)** on \(exercise). That's a new personal best.",
            "\(exercise), **\(record)**. Personal best. Well earned.",
        ], seed: seed)
    }

    static func warmUpDone(seed: String) -> String {
        pick([
            "Warm-ups done. Here come the working sets.",
            "Warmed up. Let's get to work.",
            "Warm-up's in. Now the real ones.",
        ], seed: seed)
    }

    static func exerciseFinished(exercise: String, allSetsHit: Bool, seed: String) -> String {
        if allSetsHit {
            return pick([
                "\(exercise) done. Every set hit. Great work.",
                "That's \(exercise) finished, every set on target. Nice.",
                "\(exercise) is in the books. Clean sweep.",
            ], seed: seed)
        }
        return pick([
            "\(exercise) is in the books. Nice work.",
            "\(exercise) done. On to the next one.",
            "That's \(exercise). Good work.",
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
        let close = pick([
            "Proud of that one, now go eat something.",
            "That was honest work, so rest up and eat well.",
            "You showed up and did the work, which is the whole trick.",
        ], seed: seed + "close")
        return [highlight, close, nextSession.map { "\($0)." }]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    /// The next plan day, mid-sentence (`workoutComplete` adds the period).
    /// `increases` counts lifts going up there; only the progression engine's
    /// one-step increases, so the count is a fact, not a forecast.
    static func nextUp(day: String, increases: Int, seed: String) -> String {
        switch increases {
        case 0:
            return "\(day) is next"
        case 1:
            return pick([
                "\(day) is next, and one lift is ready to go up",
                "\(day) is next, with one lift ready to move up",
            ], seed: seed + "next")
        default:
            return pick([
                "\(day) is next, and **\(increases)** lifts are ready to go up",
                "\(day) is next, with **\(increases)** lifts ready to move up",
            ], seed: seed + "next")
        }
    }

    static func finishedEarly(setsDone: Int, seed: String) -> String {
        let sets = setsDone == 1 ? "1 set is 1 more" : "\(setsDone) sets is \(setsDone) more"
        return pick([
            "\(sets) than the couch got. Some days are like that, and that's fine.",
            "\(sets) than zero. Showing up counts, and you showed up.",
            "Short one today. \(sets) than nothing, and I'll take it.",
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
