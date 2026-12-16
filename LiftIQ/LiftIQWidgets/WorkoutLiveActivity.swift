import ActivityKit
import SwiftUI
import WidgetKit

/// Lock Screen banner and Dynamic Island for an in-progress workout, in the
/// app's Hexbar look: charcoal ground, the exercise name in the condensed
/// display face, the weight as the big orange number. Shows the current set,
/// a rest countdown while resting, what's next, and set progress. Timers use
/// `timerInterval` so they count without updates.
struct WorkoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Ember.background)
                .activitySystemActionForegroundColor(Ember.accent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        if context.state.isResting {
                            Text("REST")
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(1.4)
                                .foregroundStyle(Ember.accent)
                        } else {
                            ExerciseName(text: context.state.exerciseName, size: 24)
                        }
                        Text(context.state.isResting ? context.state.exerciseName : context.state.detail)
                            .font(.system(size: 13))
                            .foregroundStyle(Ember.textMuted)
                            .lineLimit(1)
                    }
                    .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if let range = context.state.restRange() {
                            Text(timerInterval: range, countsDown: true)
                                .font(.hexNumeral(40))
                                .foregroundStyle(Ember.accent)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: 110, alignment: .trailing)
                        } else if context.state.isResting {
                            Text("GO")
                                .font(.hexNumeral(40))
                                .foregroundStyle(Ember.accent)
                        } else if let weight = context.state.weightValue {
                            WeightFigure(value: weight, unit: context.state.weightUnit, size: 40)
                        }
                    }
                    .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        SetProgressBar(completed: context.state.completedSets, total: context.state.totalSets)
                        HStack {
                            if let next = context.state.nextLine {
                                Text(next)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            ElapsedTimer(startedAt: context.attributes.startedAt)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Ember.textMuted)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                HexMark(size: 14)
            } compactTrailing: {
                if let range = context.state.restRange() {
                    Text(timerInterval: range, countsDown: true)
                        .font(.hexNumeral(17))
                        .foregroundStyle(Ember.accent)
                        .frame(maxWidth: 44)
                } else if context.state.isResting {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Ember.accent)
                } else {
                    Text("\(context.state.completedSets)/\(context.state.totalSets)")
                        .font(.hexNumeral(17))
                        .foregroundStyle(Ember.text)
                }
            } minimal: {
                if let range = context.state.restRange() {
                    ProgressView(timerInterval: range, countsDown: true, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                        .progressViewStyle(.circular)
                        .tint(Ember.accent)
                } else {
                    HexMark(size: 14)
                }
            }
            .keylineTint(Ember.accent)
        }
    }
}

// MARK: - Lock Screen

private struct LockScreenView: View {
    let context: ActivityViewContext<WorkoutActivityAttributes>

    private var state: WorkoutActivityAttributes.ContentState { context.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header

            if let range = state.restRange() {
                restRow(countdown: Text(timerInterval: range, countsDown: true))
            } else if state.isResting {
                // Rest ran out while the app was suspended; the next set is up.
                restRow(countdown: Text("GO"))
            } else {
                setRow
            }

            VStack(alignment: .leading, spacing: 7) {
                SetProgressBar(completed: state.completedSets, total: state.totalSets)
                if !state.isResting {
                    HStack {
                        if let next = state.nextUpLabel {
                            Text(next).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text("\(state.completedSets) of \(state.totalSets) sets")
                            .monospacedDigit()
                            .fixedSize()
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Ember.textMuted)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
    }

    private var header: some View {
        HStack(spacing: 7) {
            HexMark(size: 12)
            Text(context.attributes.workoutName.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(Ember.textMuted)
                .lineLimit(1)
            Spacer(minLength: 8)
            ElapsedTimer(startedAt: context.attributes.startedAt)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Ember.textMuted)
        }
    }

    /// Mid-set: name and target on the left, the weight as the big number.
    private var setRow: some View {
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                ExerciseName(text: state.exerciseName, size: 30)
                Text(state.detail)
                    .font(.system(size: 14))
                    .foregroundStyle(Ember.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 4)
            if let weight = state.weightValue {
                WeightFigure(value: weight, unit: state.weightUnit, size: 52)
            }
        }
    }

    /// Resting: the countdown is the big number, what's next on the right.
    private func restRow(countdown: Text) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("REST")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(Ember.accent)
                countdown
                    .font(.hexNumeral(52))
                    .foregroundStyle(Ember.text)
                    .frame(maxWidth: 120, alignment: .leading)
            }
            Spacer(minLength: 4)
            if let title = state.nextTitle ?? state.nextUpLabel {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("UP NEXT")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.3)
                        .foregroundStyle(Ember.textMuted)
                    ExerciseName(text: title, size: 20)
                        .multilineTextAlignment(.trailing)
                    if let weight = state.nextWeightValue {
                        WeightFigure(value: weight, unit: state.weightUnit, size: 26)
                    }
                }
            }
        }
    }
}

// MARK: - Pieces

/// Hexbar's colors for the extension, which can't see the app's
/// `Color+Theme.swift`. Keep in step with those tokens (dark only).
private enum Ember {
    /// liftBackground #121013
    static let background = Color(red: 0x12 / 255, green: 0x10 / 255, blue: 0x13 / 255)
    /// liftLine #332D35
    static let line = Color(red: 0x33 / 255, green: 0x2D / 255, blue: 0x35 / 255)
    /// liftText #F6F1EE
    static let text = Color(red: 0xF6 / 255, green: 0xF1 / 255, blue: 0xEE / 255)
    /// liftTextMuted #A59DA5
    static let textMuted = Color(red: 0xA5 / 255, green: 0x9D / 255, blue: 0xA5 / 255)
    /// AccentColor #F27D45 — accent text, numbers and progress; never under white text.
    static let accent = Color(red: 0xF2 / 255, green: 0x7D / 255, blue: 0x45 / 255)
}

private extension Font {
    /// Barlow Condensed Bold, bundled in the extension (UIAppFonts).
    static func hexDisplay(_ size: CGFloat) -> Font {
        .custom("BarlowCondensed-Bold", fixedSize: size)
    }

    static func hexNumeral(_ size: CGFloat) -> Font {
        hexDisplay(size).monospacedDigit()
    }
}

private extension WorkoutActivityAttributes.ContentState {
    /// The set and its target without the weight (older states: the full label).
    var detail: String { setDetail ?? setLabel }

    /// "Next: Bench Press · Set 3 · 185 lb" for the Dynamic Island's bottom line.
    var nextLine: String? {
        guard let title = nextTitle else { return nextUpLabel }
        guard let weight = nextWeightValue else { return "Next: \(title)" }
        return "Next: \(title) · \(weight) \(weightUnit ?? "")"
    }
}

private struct ExerciseName: View {
    let text: String
    let size: CGFloat

    var body: some View {
        Text(text.uppercased())
            .font(.hexDisplay(size))
            .foregroundStyle(Ember.text)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

private struct WeightFigure: View {
    let value: String
    let unit: String?
    let size: CGFloat

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 3) {
            Text(value)
                .font(.hexNumeral(size))
                .foregroundStyle(Ember.accent)
            if let unit {
                Text(unit)
                    .font(.system(size: max(11, size * 0.27), weight: .semibold))
                    .foregroundStyle(Ember.textMuted)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

private struct SetProgressBar: View {
    let completed: Int
    let total: Int

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Ember.line)
                Capsule()
                    .fill(Ember.accent)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel("\(completed) of \(total) sets done")
    }

    private var fraction: CGFloat {
        guard total > 0 else { return 0 }
        return min(1, max(0, CGFloat(completed) / CGFloat(total)))
    }
}

private struct ElapsedTimer: View {
    let startedAt: Date

    var body: some View {
        Text(timerInterval: startedAt...startedAt.addingTimeInterval(12 * 3600), countsDown: false)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 70, alignment: .trailing)
    }
}

/// The Hexbar mark: a pointy-top hexagon in the accent.
private struct HexMark: View {
    let size: CGFloat

    var body: some View {
        Hexagon()
            .fill(Ember.accent)
            .frame(width: size * 0.93, height: size)
            .accessibilityHidden(true)
    }
}

private struct Hexagon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.5, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + h * 0.25))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + h * 0.75))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.5, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + h * 0.75))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + h * 0.25))
        path.closeSubpath()
        return path
    }
}
