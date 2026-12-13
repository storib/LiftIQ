import SwiftUI

/// The workout-complete celebration (Hexbar spec, "Workout complete"),
/// followed by the recap: records, milestones, the per-exercise breakdown,
/// "How hard was it?", notes and Done. Between them, the look ahead: what
/// today's sets mean for each lift next time, and the next plan day
/// (`PostWorkoutCoaching`, the same numbers Today will show).
///
/// A full finish (every working set done) gets WORKOUT COMPLETE, a
/// per-workout headline, Earned today and a success haptic. Finishing early
/// gets the calmer version: WORKOUT LOGGED, "Called it early.", fewer and
/// dimmer embers. `WorkoutCelebration` decides which.
struct WorkoutSummaryView: View {
    let session: WorkoutSession
    let sessionPRs: [PersonalRecord]
    /// Arrives asynchronously after the cover is up; the section animates in.
    var milestones: [Milestone] = []
    /// Also arrives after the cover is up; nil leaves both sections out.
    var coaching: PostWorkoutCoaching? = nil
    let celebration: WorkoutCelebration
    let unitSystem: UnitSystem
    let onSaveMoodAndNotes: (Int?, String?) -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var notes: String = ""

    /// Slider position, 1...5. Only committed as a mood once the user has
    /// actually touched the slider, so `mood` stays nil by default.
    @State private var moodSliderValue: Double = 3
    @State private var hasRatedMood = false

    /// Drives the staggered fade-up of the celebration's parts.
    @State private var revealed = false

    private var selectedMood: Int? {
        hasRatedMood ? Int(moodSliderValue.rounded()) : nil
    }

    var body: some View {
        ZStack {
            Color.liftBackground.ignoresSafeArea()

            EmberField(isCalm: !celebration.isFullFinish)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            ScrollView {
                VStack(alignment: .leading, spacing: LiftLayout.sectionGap) {
                    header
                        .modifier(FadeUp(step: 0, visible: revealed, reduceMotion: reduceMotion))

                    statsRow
                        .modifier(FadeUp(step: 1, visible: revealed, reduceMotion: reduceMotion))

                    if celebration.isFullFinish && !celebration.earned.isEmpty {
                        earnedSection
                            .modifier(FadeUp(step: 2, visible: revealed, reduceMotion: reduceMotion))
                    }

                    coachBlock
                        .modifier(FadeUp(step: 3, visible: revealed, reduceMotion: reduceMotion))

                    Group {
                        if !milestones.isEmpty {
                            milestoneSection
                                .transition(.opacity)
                        }

                        if !sessionPRs.isEmpty {
                            recordsSection
                        }

                        if let coaching, !coaching.nextTime.isEmpty || coaching.todayNotCounted {
                            nextTimeSection(coaching)
                                .transition(.opacity)
                        }

                        if let next = coaching?.nextSession {
                            nextSessionSection(next)
                                .transition(.opacity)
                        }

                        exerciseBreakdown

                        moodSection

                        notesSection

                        doneButton
                    }
                    .modifier(FadeUp(step: 4, visible: revealed, reduceMotion: reduceMotion))
                }
                .padding(.horizontal, LiftLayout.workoutMargin)
                .padding(.top, LiftLayout.space40)
                .padding(.bottom, LiftLayout.space24)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .interactiveDismissDisabled()
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: 0.35), value: milestones)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: 0.35), value: coaching)
        .onChange(of: milestones) { _, new in
            if !new.isEmpty { Haptics.success() }
        }
        .task {
            revealed = true
            if celebration.isFullFinish {
                Haptics.success()
                // The headline lands 0.2 s later in the stagger.
                try? await Task.sleep(for: .milliseconds(250))
                Haptics.heavy()
            } else if !milestones.isEmpty {
                Haptics.success()
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            SectionLabel(celebration.label, isLive: celebration.isFullFinish)
            Text(celebration.headline(workoutName: session.workoutName, seed: session.id))
                .hexStyle(.displayXL)
                .foregroundStyle(Color.liftText)
                .lineLimit(3)
                .minimumScaleFactor(0.5)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Stats

    private var statsRow: some View {
        HStack(alignment: .top, spacing: LiftLayout.space16) {
            CelebrationStat(
                value: "\(max(1, session.durationSeconds / 60))",
                caption: "Minutes"
            )
            CelebrationStat(
                value: "\(celebration.workingSetsDone)",
                caption: celebration.workingSetsDone == 1 ? "Set" : "Sets"
            )
            CelebrationStat(
                value: Int(UnitConversionService.convertWeight(session.totalVolumeKg, to: unitSystem).rounded()).formatted(),
                caption: "\(UnitConversionService.weightLabel(for: unitSystem)) moved"
            )
        }
    }

    // MARK: - Earned today

    private var earnedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Earned today")
                .padding(.bottom, LiftLayout.space4)
            ForEach(celebration.earned) { lift in
                HexListRow(
                    title: lift.exerciseName,
                    showsHairline: lift.id != celebration.earned.last?.id
                ) {
                    HStack(spacing: LiftLayout.space4) {
                        Image(systemName: "arrow.up")
                            .font(.system(.footnote, weight: .bold))
                        Text(lift.weightKg.asWeight(unit: unitSystem))
                            .hexStyle(.numeralM)
                    }
                    .foregroundStyle(Color.liftAccent)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(lift.exerciseName), up to \(lift.weightKg.asWeight(unit: unitSystem))")
            }
        }
    }

    // MARK: - Coach

    private var coachBlock: some View {
        CoachBlock(
            headline: celebration.isFullFinish ? "Good work today." : "Still counts.",
            message: celebration.coachLine(
                prs: sessionPRs, unit: unitSystem, seed: session.id,
                nextUpIncreases: nextUpIncreases
            )
        )
    }

    /// Lifts going up on the next day, when the preview is for the day the
    /// coach names.
    private var nextUpIncreases: Int {
        guard let next = coaching?.nextSession, next.name == celebration.nextWorkoutName else { return 0 }
        return next.increaseCount
    }

    // MARK: - Next time

    private func nextTimeSection(_ coaching: PostWorkoutCoaching) -> some View {
        let lifts = coaching.nextTime
        return VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Next time")
                .padding(.bottom, LiftLayout.space4)
            if lifts.isEmpty && coaching.todayNotCounted {
                Text(PostWorkoutCoaching.notCountedLine)
                    .hexStyle(.body)
                    .foregroundStyle(Color.liftText)
                    .padding(.vertical, LiftLayout.space12)
            }
            ForEach(lifts) { lift in
                HexListRow(
                    title: lift.exerciseName,
                    detail: lift.detail(unit: unitSystem),
                    showsHairline: lift.id != lifts.last?.id
                ) {
                    targetView(lift.target)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func targetView(_ target: PostWorkoutCoaching.Target) -> some View {
        switch target {
        case .weight(let kg, let isUp):
            weightView(kg: kg, isUp: isUp)
        case .reps(let reps):
            Text("\(reps) reps")
                .hexStyle(.numeralM)
                .foregroundStyle(Color.liftText)
        case .seconds(let seconds):
            Text(Formatters.holdString(from: seconds))
                .hexStyle(.numeralM)
                .foregroundStyle(Color.liftText)
        }
    }

    /// Accent with an up arrow when it goes up, as on Today.
    private func weightView(kg: Double, isUp: Bool) -> some View {
        HStack(spacing: LiftLayout.space4) {
            if isUp {
                Image(systemName: "arrow.up")
                    .font(.system(.footnote, weight: .bold))
                    .accessibilityLabel("Goes up")
            }
            Text(kg.asWeight(unit: unitSystem))
                .hexStyle(.numeralM)
        }
        .foregroundStyle(isUp ? Color.liftAccent : Color.liftText)
    }

    // MARK: - Up next

    private func nextSessionSection(_ next: PostWorkoutCoaching.NextSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Up next")
                .padding(.bottom, LiftLayout.space4)
            Text(next.name)
                .hexStyle(.displayM)
                .foregroundStyle(Color.liftText)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            Text(next.summaryLine)
                .hexStyle(.secondary)
                .foregroundStyle(Color.liftTextMuted)
                .padding(.bottom, LiftLayout.space4)
            ForEach(Array(next.lifts.enumerated()), id: \.element.id) { index, lift in
                HexListRow(
                    number: "\(index + 1)",
                    title: lift.exerciseName,
                    detail: lift.setsAndReps,
                    showsHairline: index < next.lifts.count - 1
                ) {
                    if let kg = lift.weightKg {
                        weightView(kg: kg, isUp: lift.isIncrease)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: - Milestones

    private var milestoneSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(milestones.count == 1 ? "Milestone" : "Milestones", isLive: true)
                .padding(.bottom, LiftLayout.space4)
            ForEach(milestones) { milestone in
                HexListRow(
                    title: milestone.title,
                    detail: milestone.subtitle,
                    showsHairline: milestone.id != milestones.last?.id
                ) {
                    Image(systemName: milestoneIcon(milestone))
                        .font(.title3)
                        .foregroundStyle(Color.liftAccent)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func milestoneIcon(_ milestone: Milestone) -> String {
        switch milestone {
        case .workoutCount: return "figure.strengthtraining.traditional"
        case .weekStreak: return "flame.fill"
        }
    }

    // MARK: - Records

    private var recordsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(sessionPRs.count == 1 ? "New record" : "New records")
                .padding(.bottom, LiftLayout.space4)
            ForEach(sessionPRs) { pr in
                HexListRow(
                    title: pr.exerciseName,
                    detail: prDescription(pr),
                    showsHairline: pr.id != sessionPRs.last?.id
                ) {
                    Image(systemName: "trophy.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.liftAccent)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: - Exercise Breakdown

    private var exerciseBreakdown: some View {
        // Logged work, not logged weight: bodyweight sets and timed holds
        // belong in the breakdown too.
        let logsWithSets = session.exerciseLogs.filter { log in
            log.sets.contains { $0.setType == .working && $0.hasLoggedWork }
        }
        return VStack(alignment: .leading, spacing: 0) {
            if !logsWithSets.isEmpty {
                SectionLabel("The work")
                    .padding(.bottom, LiftLayout.space4)
                ForEach(Array(logsWithSets.enumerated()), id: \.element.id) { index, log in
                    let workingSets = log.sets.filter { $0.setType == .working && $0.hasLoggedWork }
                    HexListRow(
                        number: "\(index + 1)",
                        title: log.exerciseName,
                        detail: bestSetLine(workingSets),
                        showsHairline: log.id != logsWithSets.last?.id
                    ) {
                        Text(workingSets.count == 1 ? "1 set" : "\(workingSets.count) sets")
                            .hexStyle(.secondary)
                            .foregroundStyle(Color.liftTextMuted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - Mood

    private var moodSection: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space12) {
            SectionLabel("How hard was it?")

            HStack(alignment: .firstTextBaseline) {
                Text(hasRatedMood ? moodLabel(displayedMood) : "Slide to rate")
                    .hexStyle(.displayM)
                    .foregroundStyle(hasRatedMood ? Color.liftAccent : Color.liftTextMuted)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: displayedMood)
                Spacer()
                Image(systemName: moodSymbol)
                    .font(.title2)
                    .foregroundStyle(hasRatedMood ? Color.liftAccent : Color.liftTextMuted)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.easeOut(duration: 0.2), value: displayedMood)
            }
            .accessibilityHidden(true)

            Slider(
                value: $moodSliderValue,
                in: 1...5,
                step: 1
            ) {
                Text("How hard was it?")
            } onEditingChanged: { _ in
                if !hasRatedMood {
                    hasRatedMood = true
                    Haptics.selection()
                }
            }
            .tint(hasRatedMood ? Color.liftAccent : Color.liftTextMuted)
            .onChange(of: moodSliderValue) { _, _ in
                // VoiceOver adjustable actions change the value without
                // triggering onEditingChanged, so commit the rating here too.
                hasRatedMood = true
                Haptics.selection()
            }
            .accessibilityValue(hasRatedMood ? moodLabel(displayedMood) : "Not rated")

            HStack {
                Text("Meh")
                Spacer()
                Text("Brutal")
            }
            .hexStyle(.secondary)
            .foregroundStyle(Color.liftTextMuted)
            .accessibilityHidden(true)
        }
    }

    /// Mood implied by the current slider position (used for display even
    /// before the rating is committed).
    private var displayedMood: Int {
        min(5, max(1, Int(moodSliderValue.rounded())))
    }

    private var moodSymbol: String {
        switch displayedMood {
        case 1: return "gauge.with.dots.needle.0percent"
        case 2: return "gauge.with.dots.needle.33percent"
        case 3: return "gauge.with.dots.needle.50percent"
        case 4: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    // MARK: - Notes

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            SectionLabel("Notes")
            TextField("How was the session?", text: $notes, axis: .vertical)
                .lineLimit(3...6)
                .hexStyle(.body)
                .foregroundStyle(Color.liftText)
                .padding(LiftLayout.space16)
                .background(Color.liftSurface)
                .clipShape(RoundedRectangle(cornerRadius: LiftLayout.controlRadius))
        }
    }

    // MARK: - Done

    private var doneButton: some View {
        Button {
            onSaveMoodAndNotes(selectedMood, notes.isEmpty ? nil : notes)
            onDismiss()
        } label: {
            Text(celebration.isFullFinish ? "Done. Nice work." : "Done")
        }
        .buttonStyle(.liftFilled)
    }

    // MARK: - Helpers

    /// The session's best working set for one exercise, phrased in whatever
    /// that exercise is measured in.
    private func bestSetLine(_ workingSets: [SetLog]) -> String? {
        if let bestHold = workingSets.filter({ $0.heldSeconds > 0 }).max(by: { $0.heldSeconds < $1.heldSeconds }) {
            return "Best: \(Formatters.holdString(from: bestHold.heldSeconds))"
        }
        let weighted = workingSets.filter { $0.weightKg > 0 }
        if let best = weighted.max(by: { $0.estimated1RM < $1.estimated1RM }) {
            let w = UnitConversionService.convertWeight(best.weightKg, to: unitSystem)
            return "Best: \(w.formatted()) \(UnitConversionService.weightLabel(for: unitSystem)) × \(best.reps)"
        }
        if let best = workingSets.max(by: { $0.reps < $1.reps }), best.reps > 0 {
            return "Best: \(best.reps) reps"
        }
        return nil
    }

    private func prDescription(_ pr: PersonalRecord) -> String {
        switch pr.type {
        case .weight:
            return "Weight: \(pr.value.asWeight(unit: unitSystem))"
        case .estimated1RM:
            return "Est. 1RM: \(pr.value.asWeight(unit: unitSystem))"
        case .reps:
            return "\(Int(pr.value)) reps"
        case .volume:
            return "Volume: \(pr.value.asWeight(unit: unitSystem))"
        case .duration:
            return "Longest hold: \(Formatters.holdString(from: Int(pr.value)))"
        }
    }

    // Difficulty ascends from 1 (too easy) to 5 (overreached).
    private func moodLabel(_ mood: Int) -> String {
        switch mood {
        case 1: return "Meh"
        case 2: return "Manageable"
        case 3: return "Solid"
        case 4: return "Tough"
        case 5: return "Brutal"
        default: return ""
        }
    }
}

// MARK: - Stat

/// One celebration stat: the number in the display face, a label under it.
private struct CelebrationStat: View {
    let value: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.hexDisplay(34, relativeTo: .title2))
                .monospacedDigit()
                .foregroundStyle(Color.liftText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .hexStyle(.label)
                .foregroundStyle(Color.liftTextMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(caption)")
    }
}

// MARK: - Staggered fade-up

/// Each part fades up 0.2 s after the one before. Reduce Motion keeps the
/// fade and drops the movement.
private struct FadeUp: ViewModifier {
    let step: Int
    let visible: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : 14)
            .animation(
                .easeOut(duration: reduceMotion ? 0.2 : 0.4).delay(Double(step) * 0.2),
                value: visible
            )
    }
}

// MARK: - Embers

/// Dots of light drifting up from the bottom of the screen behind the
/// celebration. Finite and cheap: one pass of a fixed set of embers, all
/// spawned in the first ~3.5 s, after which the timeline stops and only the
/// static glow remains. Reduce Motion shows the glow alone. Calm (an early
/// finish) uses fewer, dimmer embers: showing up still counts.
private struct EmberField: View {
    let isCalm: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startDate = Date()
    @State private var isFinished = false

    private static let embers: [Ember] = (0..<18).map(Ember.init(index:))
    private static let calmCount = 8

    var body: some View {
        ZStack {
            glow
            if !reduceMotion && !isFinished {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isFinished)) { context in
                    Canvas { canvas, size in
                        let elapsed = context.date.timeIntervalSince(startDate)
                        let embers = isCalm ? Array(Self.embers.prefix(Self.calmCount)) : Self.embers
                        for ember in embers {
                            ember.draw(in: &canvas, size: size, elapsed: elapsed, dim: isCalm)
                        }
                    }
                }
                .task {
                    try? await Task.sleep(for: .seconds(Ember.maxEnd + 0.5))
                    isFinished = true
                }
            }
        }
    }

    /// A soft warm light at the bottom edge.
    private var glow: some View {
        GeometryReader { proxy in
            RadialGradient(
                colors: [Color.liftAccent.opacity(isCalm ? 0.10 : 0.18), Color.liftAccent.opacity(0)],
                center: .bottom,
                startRadius: 0,
                endRadius: max(proxy.size.width, proxy.size.height) * 0.55
            )
        }
    }
}

private struct Ember {
    static let maxDelay: Double = 3.5
    static let maxDuration: Double = 6
    static var maxEnd: Double { maxDelay + maxDuration }

    let x: Double
    let diameter: Double
    let delay: Double
    let duration: Double
    let drift: Double
    let phase: Double
    let isSecondary: Bool

    /// Deterministic pseudo-random layout per index, so a redraw never
    /// reshuffles the embers.
    init(index: Int) {
        func random(_ k: Int) -> Double {
            let v = sin(Double(index) * 12.9898 + Double(k) * 78.233) * 43758.5453
            return v - floor(v)
        }
        x = 0.06 + random(1) * 0.88
        diameter = 3 + random(2) * 3
        delay = random(3) * Self.maxDelay
        duration = 4 + random(4) * (Self.maxDuration - 4)
        drift = 6 + random(5) * 14
        phase = random(6) * .pi * 2
        isSecondary = index % 5 == 4
    }

    func draw(in canvas: inout GraphicsContext, size: CGSize, elapsed: Double, dim: Bool) {
        let progress = (elapsed - delay) / duration
        guard progress > 0, progress < 1 else { return }
        let fadeIn = 0.15
        var alpha = progress < fadeIn ? progress / fadeIn : (1 - progress) / (1 - fadeIn)
        alpha *= dim ? 0.45 : 0.85
        let y = size.height * (1.02 - progress * 0.75)
        let cx = size.width * x + sin(progress * .pi * 1.6 + phase) * drift
        let rect = CGRect(x: cx - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter)
        let color = isSecondary ? Color.liftSecondary : Color.liftAccent
        canvas.fill(Path(ellipseIn: rect), with: .color(color.opacity(alpha)))
    }
}
