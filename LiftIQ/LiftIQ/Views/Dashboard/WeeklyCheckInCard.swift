import SwiftUI

/// Dashboard card for the weekly AI check-in. Consent is handled the same
/// way as AIModifySheet: personal training data goes to Claude only after
/// the user has agreed to the current consent version.
struct WeeklyCheckInCard: View {
    @Environment(AppDependencies.self) private var dependencies
    @Bindable var viewModel: WeeklyCheckInViewModel

    @State private var showingConsent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: LiftLayout.space8) {
                    Text("Coach")
                        .hexStyle(.coachLabel)
                        .foregroundStyle(Color.accentColor)
                    Text("Last week, reviewed.")
                        .hexStyle(.displayM)
                        .foregroundStyle(Color.liftText)
                    Text(weekLabel)
                        .hexStyle(.secondary)
                        .foregroundStyle(Color.liftTextMuted)
                }
                Spacer()
                Button {
                    viewModel.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.liftTextMuted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss weekly check-in")
            }

            switch viewModel.state {
            case .ready:
                Text("A short read on last week: what went well, and one thing to try next.")
                    .hexStyle(.bodyL)
                    .foregroundStyle(Color.liftText)
                    .fixedSize(horizontal: false, vertical: true)
                generateButton(title: "Review my week")

            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Reading last week…")
                        .hexStyle(.bodyL)
                        .foregroundStyle(Color.liftTextMuted)
                }
                .frame(maxWidth: .infinity, minHeight: 44)

            case .result(let insights):
                resultBody(insights)

            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Color.liftDanger)
                generateButton(title: "Try again")

            case .hidden:
                EmptyView()
            }
        }
        .padding(LiftLayout.blockPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.liftCoach)
        .clipShape(RoundedRectangle(cornerRadius: LiftLayout.blockRadius))
        .sheet(isPresented: $showingConsent) {
            AIConsentSheet(
                onAccept: {
                    showingConsent = false
                    Task { await viewModel.generate(aiService: dependencies.aiService) }
                },
                onDecline: { showingConsent = false }
            )
            .interactiveDismissDisabled()
        }
    }

    private func generateButton(title: String) -> some View {
        Button {
            if AIConsentManager.hasConsented {
                Task { await viewModel.generate(aiService: dependencies.aiService) }
            } else {
                showingConsent = true
            }
        } label: {
            Text(title)
        }
        .buttonStyle(QuietActionButtonStyle(color: .liftAccent))
    }

    private func resultBody(_ insights: WeeklyInsights) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(ratingLabel(insights.overallRating), systemImage: ratingIcon(insights.overallRating))
                .font(.caption.weight(.semibold))
                .foregroundStyle(ratingTint(insights.overallRating))
            ForEach(Array(insights.insights.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top, spacing: 8) {
                    Text("\u{2022}")
                    Text(line)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .hexStyle(.bodyL)
                .foregroundStyle(Color.liftText)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.right")
                    .foregroundStyle(Color.accentColor)
                Text("Next week: \(insights.actionItem)")
                    .hexStyle(.bodyL)
                    .foregroundStyle(Color.liftText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
        }
    }

    private var weekLabel: String {
        let start = viewModel.reviewWeekStart
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
        return "\(start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func ratingLabel(_ rating: WeeklyInsights.Rating) -> String {
        switch rating {
        case .great: return "Great week"
        case .good: return "Good week"
        case .needsAttention: return "Worth a look"
        }
    }

    private func ratingIcon(_ rating: WeeklyInsights.Rating) -> String {
        switch rating {
        case .great: return "star.fill"
        case .good: return "checkmark.circle.fill"
        case .needsAttention: return "exclamationmark.circle.fill"
        }
    }

    private func ratingTint(_ rating: WeeklyInsights.Rating) -> Color {
        switch rating {
        case .great: return Color.liftSuccess
        case .good: return Color.accentColor
        case .needsAttention: return Color.liftWarning
        }
    }
}
