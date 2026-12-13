import SwiftUI

/// Floating rest bar: raised surface, radius 22, 12 pt from the screen
/// edges. Progress ring, the time in Display M, "Rest" and what comes next,
/// then −15, +15 and Skip. Minimizes to a one-line pill (sticky for the
/// session). Display only: the countdown itself is wall-clock driven in
/// `RestTimerController`.
struct RestTimerView: View {
    let secondsRemaining: Int
    let totalSeconds: Int
    /// "Next: Bench Press · Set 2 of 3"; nil when nothing is left.
    var nextLabel: String? = nil
    @Binding var isMinimized: Bool
    let onSkip: () -> Void
    let onAdjust: (Int) -> Void

    private static let radius: CGFloat = 22

    var body: some View {
        Group {
            if isMinimized {
                minimizedPill
            } else {
                expandedBar
            }
        }
        .background(Color.liftSurfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Self.radius)
                .strokeBorder(Color.liftLine, lineWidth: LiftLayout.hairline)
        }
        .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
        .padding(.horizontal, LiftLayout.space12)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: isMinimized)
    }

    // MARK: - Expanded

    private var expandedBar: some View {
        VStack(spacing: LiftLayout.space12) {
            HStack(spacing: LiftLayout.space12) {
                ring(lineWidth: 4)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(Formatters.timerString(from: secondsRemaining))
                        .hexStyle(.displayM)
                        .foregroundStyle(Color.liftText)
                        .contentTransition(.numericText())
                    Text(restLine)
                        .hexStyle(.secondary)
                        .foregroundStyle(Color.liftTextMuted)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Rest, \(Formatters.timerString(from: secondsRemaining)) remaining")

                Spacer(minLength: 0)

                Button {
                    isMinimized = true
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.liftTextMuted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimize rest timer")
            }

            HStack(spacing: LiftLayout.space8) {
                pillButton("\u{2212}15", accessibility: "Subtract 15 seconds") { onAdjust(-15) }
                pillButton("+15", accessibility: "Add 15 seconds") { onAdjust(15) }
                pillButton("Skip", accessibility: "Skip rest", emphasized: true) { onSkip() }
            }
        }
        .padding(LiftLayout.space16)
    }

    // MARK: - Minimized

    private var minimizedPill: some View {
        HStack(spacing: LiftLayout.space12) {
            Button {
                isMinimized = false
            } label: {
                HStack(spacing: LiftLayout.space8) {
                    ring(lineWidth: 3)
                        .frame(width: 24, height: 24)
                    Text(Formatters.timerString(from: secondsRemaining))
                        .hexStyle(.numeralM)
                        .foregroundStyle(Color.liftText)
                        .contentTransition(.numericText())
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.liftTextMuted)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Rest timer, \(Formatters.timerString(from: secondsRemaining)) remaining")
            .accessibilityHint("Expands the rest timer")

            Spacer(minLength: 0)

            pillButton("+15", accessibility: "Add 15 seconds") { onAdjust(15) }
                .fixedSize()
            pillButton("Skip", accessibility: "Skip rest", emphasized: true) { onSkip() }
                .fixedSize()
        }
        .padding(.horizontal, LiftLayout.space16)
        .padding(.vertical, LiftLayout.space4)
    }

    // MARK: - Parts

    private var restLine: String {
        guard let nextLabel else { return "Rest" }
        return "Rest · \(nextLabel)"
    }

    /// Drains linearly with the remaining time.
    private func ring(lineWidth: CGFloat) -> some View {
        ZStack {
            Circle()
                .stroke(Color.liftLine, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: progress)
        }
        .accessibilityHidden(true)
    }

    /// Pill-radius control on the line colour; Skip reads in accent.
    private func pillButton(
        _ title: String,
        accessibility: String,
        emphasized: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.subheadline, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(emphasized ? Color.accentColor : Color.liftText)
                .padding(.horizontal, LiftLayout.space16)
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay(Capsule().strokeBorder(Color.liftLine, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
    }

    private var progress: Double {
        guard totalSeconds > 0 else { return 0 }
        return Double(secondsRemaining) / Double(totalSeconds)
    }
}
