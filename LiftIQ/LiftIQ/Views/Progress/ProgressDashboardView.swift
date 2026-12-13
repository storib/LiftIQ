import SwiftUI
import Charts

struct ProgressDashboardView: View {
    @Environment(AppDependencies.self) private var dependencies
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var sessionPendingDeletion: WorkoutSession?

    // Chart state
    @State private var selectedExerciseId: String?
    @State private var progressRecords: [ProgressRecord] = []
    @State private var isLoadingRecords = false
    @State private var overview: ProgressOverview?
    /// Readiness-adjusted sessions in the overview window: their records
    /// stay on the charts but never feed a strength trend.
    @State private var easySessionIds: Set<String> = []

    private var unitSystem: UnitSystem {
        dependencies.authService.currentUser?.profile.unitSystem ?? .imperial
    }

    private var weightUnit: String {
        UnitConversionService.weightLabel(for: unitSystem)
    }

    /// Workouts and volume for the current Monday-start week, from the same
    /// recent-sessions list (and the same rule) the Dashboard used.
    private var weeklyStats: WeeklyStats {
        WeeklyStats.compute(sessions: dependencies.workoutService.recentSessions)
    }

    /// Exercises the user can chart, derived from the exercises present in
    /// their recent PRs (each PR carries the id + display name).
    private var exerciseOptions: [(id: String, name: String)] {
        var seen = Set<String>()
        var options: [(id: String, name: String)] = []
        for pr in dependencies.progressService.recentPRs where !seen.contains(pr.exerciseId) {
            seen.insert(pr.exerciseId)
            options.append((id: pr.exerciseId, name: pr.exerciseName))
        }
        return options.sorted { $0.name < $1.name }
    }

    private var selectedExerciseName: String {
        exerciseOptions.first { $0.id == selectedExerciseId }?.name ?? "Exercise"
    }

    var body: some View {
        Group {
            if isLoading && !hasLoaded {
                LoadingView()
            } else if let errorMessage {
                ErrorView(message: errorMessage) {
                    Task { await load() }
                }
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.liftBackground)
        .navigationTitle("Progress")
        .task {
            await load()
        }
        .confirmationDialog(
            "Delete this workout?",
            isPresented: Binding(
                get: { sessionPendingDeletion != nil },
                set: { if !$0 { sessionPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Workout", role: .destructive) {
                if let session = sessionPendingDeletion {
                    Task {
                        try? await dependencies.workoutService.deleteSession(session)
                        await load()
                    }
                }
                sessionPendingDeletion = nil
            }
        } message: {
            Text("This removes the workout and any records it set. This can't be undone.")
        }
    }

    /// Sections sit directly on the background, 32 pt apart with a hairline
    /// between them; no nested cards.
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LiftLayout.sectionGap) {
                thisWeekSection

                if let overview, overview.weeklyStrengthIndex.count >= 2 {
                    Hairline()
                    overviewSection(overview)
                }

                Hairline()
                chartsSection

                Hairline()
                recentPRsSection

                if !dependencies.workoutService.recentSessions.isEmpty {
                    Hairline()
                    historySection
                }
            }
            .padding(.horizontal, LiftLayout.screenMargin)
            .padding(.vertical, LiftLayout.space24)
        }
        .background(Color.liftBackground)
        .refreshable {
            await load()
        }
    }

    // MARK: - This week

    private var thisWeekSection: some View {
        let stats = weeklyStats
        let volume = UnitConversionService.convertWeight(stats.volumeKg, to: unitSystem)
        return VStack(alignment: .leading, spacing: LiftLayout.space12) {
            SectionLabel("This week")
            HStack(alignment: .top, spacing: LiftLayout.space24) {
                statTile(
                    label: nil,
                    value: "\(stats.sessionCount)",
                    detail: stats.sessionCount == 1 ? "workout" : "workouts"
                )
                statTile(
                    label: nil,
                    value: Int(volume).formatted(),
                    detail: "\(weightUnit) lifted"
                )
            }
        }
    }

    // MARK: - Recent PRs

    private var recentPRsSection: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            SectionLabel("Recent PRs")

            let prs = Array(dependencies.progressService.recentPRs.prefix(5))
            if prs.isEmpty {
                Text("No personal records yet. They'll show up here.")
                    .hexStyle(.body)
                    .foregroundStyle(Color.liftTextMuted)
                    .padding(.vertical, LiftLayout.space12)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(prs.enumerated()), id: \.element.id) { index, pr in
                        HexListRow(
                            title: pr.exerciseName,
                            detail: prDescription(pr),
                            showsHairline: index < prs.count - 1
                        ) {
                            Text(pr.achievedAt.shortDate)
                                .hexStyle(.secondary)
                                .foregroundStyle(Color.liftTextMuted)
                        }
                    }
                }
            }
        }
    }

    // MARK: - History

    private var historySection: some View {
        let sessions = Array(dependencies.workoutService.recentSessions.prefix(5))
        return VStack(alignment: .leading, spacing: LiftLayout.space8) {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel("History")
                Spacer()
                NavigationLink {
                    WorkoutHistoryView()
                } label: {
                    Text("See all")
                        .hexStyle(.body)
                        .foregroundStyle(Color.liftAccent)
                        .frame(minHeight: LiftLayout.minTouchTarget)
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                    NavigationLink {
                        SessionDetailView(session: session)
                    } label: {
                        VStack(spacing: 0) {
                            SessionRowContent(session: session, unitSystem: unitSystem)
                                .foregroundStyle(Color.liftText)
                                .padding(.vertical, LiftLayout.space12)
                                .frame(minHeight: LiftLayout.minTouchTarget)
                            if index < sessions.count - 1 {
                                Hairline()
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Delete Workout", role: .destructive) {
                            sessionPendingDeletion = session
                        }
                    }
                }
            }
        }
    }

    // MARK: - Overview (all exercises)

    private func overviewSection(_ overview: ProgressOverview) -> some View {
        VStack(alignment: .leading, spacing: LiftLayout.space24) {
            VStack(alignment: .leading, spacing: LiftLayout.space12) {
                SectionLabel("Overview")

                HStack(alignment: .top, spacing: LiftLayout.space24) {
                    statTile(
                        label: "Strength",
                        value: overview.strengthChangePercent.map { "\($0 >= 0 ? "+" : "")\($0.formatted(decimals: 1))%" } ?? "—",
                        detail: baselineDetail(overview),
                        // Colour is a verdict: accent only when the trend fit is
                        // confident, never for a delta inside the noise.
                        valueColor: overview.trend?.verdict == .progressing ? Color.liftAccent : Color.liftText
                    )
                    statTile(
                        label: "Days / week",
                        value: recentTrainingDaysPerWeek(overview).formatted(decimals: 1),
                        detail: "last 4 weeks"
                    )
                }
            }

            strengthIndexChart(overview)
            totalVolumeChart(overview)
        }
    }

    private func statTile(
        label: String?,
        value: String,
        detail: String,
        valueColor: Color = Color.liftText
    ) -> some View {
        VStack(alignment: .leading, spacing: LiftLayout.space4) {
            if let label {
                Text(label)
                    .hexStyle(.label)
                    .foregroundStyle(Color.liftTextMuted)
            }
            Text(value)
                .hexStyle(.displayM)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .hexStyle(.secondary)
                .foregroundStyle(Color.liftTextMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Names the comparison point concretely ("since Jul") — the baseline is
    /// each lift's start inside the rolling 26-week window, which is the
    /// user's actual start only for histories shorter than the window.
    private func baselineDetail(_ overview: ProgressOverview) -> String {
        guard let first = overview.weeklyStrengthIndex.first else { return "vs. baseline" }
        return "since \(first.weekStart.formatted(.dateTime.month(.abbreviated)))"
    }

    private func recentTrainingDaysPerWeek(_ overview: ProgressOverview) -> Double {
        let recent = overview.weeklyTrainingDays.suffix(4)
        guard !recent.isEmpty else { return 0 }
        return recent.reduce(0) { $0 + $1.value } / Double(recent.count)
    }

    private func overviewTrendCaption(_ overview: ProgressOverview) -> String {
        guard let trend = overview.trend else {
            return "Each lift is measured against its own starting point, then averaged."
        }
        let pct = abs(trend.annualRate * 100)
        switch trend.verdict {
        case .insufficientData:
            return "Every lift vs. its own starting point, averaged. Trend verdicts unlock after ~8 weeks."
        case .unclear:
            return "Trend: too early to call — keep logging and check back."
        case .progressing:
            return "Overall strength trending up ≈ \(pct.formatted(decimals: 0))%/yr."
        case .declining:
            return "Overall strength trending down ≈ \(pct.formatted(decimals: 0))%/yr — check recovery, or try a lighter week."
        }
    }

    private func strengthIndexChart(_ overview: ProgressOverview) -> some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            chartTitle("Overall strength")
            chartCaption(overviewTrendCaption(overview))

            Chart(overview.weeklyStrengthIndex) { point in
                LineMark(
                    x: .value("Week", point.weekStart, unit: .weekOfYear),
                    y: .value("Change", (point.value - 1) * 100)
                )
                .foregroundStyle(Color.liftAccent)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)

                PointMark(
                    x: .value("Week", point.weekStart, unit: .weekOfYear),
                    y: .value("Change", (point.value - 1) * 100)
                )
                .foregroundStyle(Color.liftAccent)
                .symbolSize(50)

                RuleMark(y: .value("Baseline", 0))
                    .foregroundStyle(Color.liftTextMuted.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            .modifier(HexChartAxes(yLabel: "% vs. start"))
            .frame(height: 180)
            .accessibilityLabel("Overall strength change across all exercises, percent versus your starting point")
        }
    }

    private func totalVolumeChart(_ overview: ProgressOverview) -> some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            chartTitle("Total weekly volume")

            Chart(overview.weeklyVolume) { point in
                BarMark(
                    x: .value("Week", point.weekStart, unit: .weekOfYear),
                    y: .value("Volume", UnitConversionService.convertWeight(point.value, to: unitSystem))
                )
                .foregroundStyle(Color.liftAccent)
                .cornerRadius(4)
            }
            .modifier(HexChartAxes(yLabel: weightUnit))
            .frame(height: 160)
            .accessibilityLabel("Total weekly training volume across all exercises")
        }
    }

    private func chartTitle(_ text: String) -> some View {
        Text(text)
            .hexStyle(.bodyL)
            .foregroundStyle(Color.liftText)
    }

    private func chartCaption(_ text: String) -> some View {
        Text(text)
            .hexStyle(.secondary)
            .foregroundStyle(Color.liftTextMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Charts

    private var chartsSection: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space24) {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel("By exercise")

                Spacer()

                if !exerciseOptions.isEmpty {
                    exercisePicker
                }
            }

            if exerciseOptions.isEmpty {
                chartEmptyState("Complete more workouts to see trends")
            } else {
                estimated1RMChart
                weeklyVolumeChart
            }
        }
        .task(id: selectedExerciseId ?? exerciseOptions.first?.id) {
            await loadRecords()
        }
    }

    private var exercisePicker: some View {
        Menu {
            Picker("Exercise", selection: Binding(
                get: { selectedExerciseId ?? exerciseOptions.first?.id ?? "" },
                set: { selectedExerciseId = $0 }
            )) {
                ForEach(exerciseOptions, id: \.id) { option in
                    Text(option.name).tag(option.id)
                }
            }
        } label: {
            HStack(spacing: LiftLayout.space4) {
                Text(selectedExerciseName)
                    .hexStyle(.body)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
            }
            .foregroundStyle(Color.liftAccent)
            .frame(minHeight: LiftLayout.minTouchTarget)
        }
        .accessibilityLabel("Select exercise for charts")
    }

    /// Records in chronological order (the repository returns newest-first).
    private var chronologicalRecords: [ProgressRecord] {
        progressRecords.sorted { $0.date < $1.date }
    }

    private struct WeeklyVolume: Identifiable {
        let weekStart: Date
        let volume: Double
        var id: Date { weekStart }
    }

    /// Total volume for the selected exercise, bucketed by calendar week and
    /// converted to the display unit.
    private var weeklyVolumes: [WeeklyVolume] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: progressRecords) { record in
            calendar.dateInterval(of: .weekOfYear, for: record.date)?.start ?? record.date
        }
        return grouped
            .map { weekStart, records in
                WeeklyVolume(
                    weekStart: weekStart,
                    volume: UnitConversionService.convertWeight(
                        records.reduce(0) { $0 + $1.totalVolume },
                        to: unitSystem
                    )
                )
            }
            .sorted { $0.weekStart < $1.weekStart }
    }

    /// Recent-window trend of the charted e1RM series. Six months balances
    /// "recent enough to act on" against the statistical reality that shorter
    /// windows of formula e1RM are pure noise.
    private var strengthTrend: StrengthTrend? {
        let cutoff = Calendar.current.date(byAdding: .day, value: -182, to: Date()) ?? .distantPast
        let recent = chronologicalRecords.filter { record in
            record.date >= cutoff && !(record.sessionId.map(easySessionIds.contains) ?? false)
        }
        return StrengthTrend.fit(dates: recent.map(\.date), e1RMs: recent.map(\.estimated1RM))
    }

    private func trendCaption(_ trend: StrengthTrend) -> String? {
        let pct = abs(trend.annualRate * 100)
        let weeks = trend.spanDays / 7
        switch trend.verdict {
        case .insufficientData:
            return nil
        case .unclear:
            return "Trend over \(weeks) wk: too early to call — e1RM readings vary ~10% set to set, "
                + "so real change takes months to show. Keep logging."
        case .progressing:
            return "Trending up ≈ \(pct.formatted(decimals: 0))%/yr over the last \(weeks) wk."
        case .declining:
            return "Trending down ≈ \(pct.formatted(decimals: 0))%/yr over the last \(weeks) wk — "
                + "check sleep, stress, and calories, or try one lighter week (−10%) and retest."
        }
    }

    private var estimated1RMChart: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            chartTitle("Estimated 1RM \u{2022} \(selectedExerciseName)")

            if let trend = strengthTrend, let caption = trendCaption(trend) {
                chartCaption(caption)
            }

            if chronologicalRecords.count < 2 {
                chartEmptyState("Complete more workouts to see trends")
            } else {
                Chart(chronologicalRecords) { record in
                    LineMark(
                        x: .value("Date", record.date),
                        y: .value("Est. 1RM", UnitConversionService.convertWeight(record.estimated1RM, to: unitSystem))
                    )
                    .foregroundStyle(Color.liftAccent)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)

                    PointMark(
                        x: .value("Date", record.date),
                        y: .value("Est. 1RM", UnitConversionService.convertWeight(record.estimated1RM, to: unitSystem))
                    )
                    .foregroundStyle(Color.liftAccent)
                    .symbolSize(50)
                }
                .modifier(HexChartAxes(yLabel: weightUnit))
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 200)
                .opacity(isLoadingRecords ? 0.5 : 1)
                .accessibilityLabel("Estimated one rep max over time for \(selectedExerciseName)")
            }
        }
    }

    private var weeklyVolumeChart: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            chartTitle("Weekly volume \u{2022} \(selectedExerciseName)")

            if weeklyVolumes.count < 2 {
                chartEmptyState("Complete more workouts to see trends")
            } else {
                Chart(weeklyVolumes) { week in
                    BarMark(
                        x: .value("Week", week.weekStart, unit: .weekOfYear),
                        y: .value("Volume", week.volume)
                    )
                    .foregroundStyle(Color.liftAccent)
                    .cornerRadius(4)
                }
                .modifier(HexChartAxes(yLabel: weightUnit))
                .frame(height: 200)
                .opacity(isLoadingRecords ? 0.5 : 1)
                .accessibilityLabel("Weekly training volume for \(selectedExerciseName)")
            }
        }
    }

    private func chartEmptyState(_ message: String) -> some View {
        Text(message)
            .hexStyle(.body)
            .foregroundStyle(Color.liftTextMuted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, LiftLayout.space32)
    }

    // MARK: - Data Loading

    private func prDescription(_ pr: PersonalRecord) -> String {
        switch pr.type {
        case .reps:
            return "\(pr.type.displayName): \(Int(pr.value))"
        case .duration:
            return "\(pr.type.displayName): \(Formatters.holdString(from: Int(pr.value)))"
        case .weight, .estimated1RM, .volume:
            let value = UnitConversionService.convertWeight(pr.value, to: unitSystem)
            return "\(pr.type.displayName): \(value.formatted()) \(weightUnit)"
        }
    }

    private func load() async {
        guard let userId = dependencies.authService.currentUserId else { return }
        isLoading = true
        errorMessage = nil
        do {
            try await dependencies.progressService.loadRecentPRs(userId: userId)
            hasLoaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
        // This week and History read the shared recent-sessions list. Like
        // the overview it is supplementary: a failed load keeps whatever the
        // service already holds instead of replacing the screen.
        try? await dependencies.workoutService.loadRecentSessions(userId: userId)
        // Overview is supplementary: a failed load never replaces the screen —
        // first load leaves the section hidden, a failed refresh keeps the
        // last successful overview. Session dates (not just weighted records)
        // feed training-day counts so bodyweight-only days aren't dropped.
        let cutoff = Calendar.current.date(byAdding: .day, value: -ProgressOverview.windowDays, to: Date()) ?? .distantPast
        let sessions = (try? await dependencies.workoutService.completedSessions(userId: userId, since: cutoff)) ?? []
        let easy = Set(sessions.filter(\.isReadinessAdjusted).map(\.id))
        easySessionIds = easy
        if let all = try? await dependencies.progressService.getAllProgressRecords(userId: userId, since: cutoff) {
            overview = ProgressOverview.compute(
                records: all, sessionDates: sessions.map(\.startedAt), easySessionIds: easy
            )
        }
        isLoading = false
    }

    private func loadRecords() async {
        guard let userId = dependencies.authService.currentUserId,
              let exerciseId = selectedExerciseId ?? exerciseOptions.first?.id else { return }
        if selectedExerciseId == nil {
            selectedExerciseId = exerciseId
        }
        isLoadingRecords = true
        // Chart data is supplementary to the PR list; on failure the charts
        // simply show their empty state rather than replacing the screen.
        progressRecords = (try? await dependencies.progressService.getProgressRecords(
            userId: userId,
            exerciseId: exerciseId
        )) ?? []
        isLoadingRecords = false
    }
}

/// Hexbar chart axes: `liftLine` grid and ticks, `liftTextMuted` labels.
private struct HexChartAxes: ViewModifier {
    let yLabel: String

    func body(content: Content) -> some View {
        content
            .chartXAxis {
                AxisMarks { _ in
                    AxisGridLine().foregroundStyle(Color.liftLine)
                    AxisTick().foregroundStyle(Color.liftLine)
                    AxisValueLabel().foregroundStyle(Color.liftTextMuted)
                }
            }
            .chartYAxis {
                AxisMarks { _ in
                    AxisGridLine().foregroundStyle(Color.liftLine)
                    AxisTick().foregroundStyle(Color.liftLine)
                    AxisValueLabel().foregroundStyle(Color.liftTextMuted)
                }
            }
            .chartYAxisLabel {
                Text(yLabel)
                    .foregroundStyle(Color.liftTextMuted)
            }
    }
}
