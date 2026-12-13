import SwiftUI
import UserNotifications

struct ProfileView: View {
    @Environment(AppDependencies.self) private var dependencies
    @State private var showingDeleteConfirmation = false
    @State private var showingDeleteFinalConfirmation = false
    @State private var isDeletingAccount = false
    @State private var deleteError: String?
    @State private var defaultRestSeconds: Int = 60
    @State private var customRestEnabled = false
    @State private var saveRestTask: Task<Void, Never>?
    @State private var settingsError: String?
    @State private var showingGettingStarted = false
    @State private var restAlertsDenied = false
    @State private var sessionReminderEnabled = SessionReminderScheduler.isEnabled
    @State private var liveActivityEnabled = WorkoutLiveActivityController.isEnabled
    @State private var betaEventsEnabled = BetaEventLogger.isEnabled
    /// Device-local; the workout screen's three-dot menu writes the same key.
    @AppStorage(WorkoutPreferences.logRPEKey) private var logRPE = false
    /// 0 means "never ask" — the switch-it-up checkpoint is opt-in.
    @State private var programRefreshWeeks: Int = 0
    @State private var trainingVariety: TrainingVariety = .balanced

    var body: some View {
        List {
            if let user = dependencies.authService.currentUser {
                Section {
                    HStack(spacing: 16) {
                        Image(systemName: "person.circle.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(Color.liftAccent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.displayName)
                                .font(.title3.bold())
                            Text(user.email)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Training Profile") {
                    LabeledContent("Experience", value: user.profile.experienceLevel.displayName)
                    LabeledContent("Goals", value: user.profile.goals.map { $0.displayName }.joined(separator: ", "))
                    LabeledContent("Schedule", value: "\(user.profile.trainingDaysPerWeek) days/week")
                    LabeledContent("Session Length", value: "\(user.profile.sessionDurationMinutes) min")
                    LabeledContent("Units", value: user.profile.unitSystem == .metric ? "Metric" : "Imperial")
                }

                Section("Equipment") {
                    NavigationLink {
                        EditEquipmentView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(user.profile.effectiveGymSetup.name)
                                Spacer()
                                Text("\(user.profile.effectiveGymSetup.equipment.count) items")
                                    .foregroundStyle(.secondary)
                            }
                            Text(user.profile.effectiveGymSetup.equipment.map(\.displayName).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            if user.profile.effectiveGymSetups.count > 1 {
                                Text("+ \(user.profile.effectiveGymSetups.count - 1) more gym\(user.profile.effectiveGymSetups.count == 2 ? "" : "s")")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                Section {
                    Toggle("Custom Rest Timer", isOn: $customRestEnabled)
                    if customRestEnabled {
                        Stepper(value: $defaultRestSeconds, in: 30...300, step: 15) {
                            HStack {
                                Text("Rest Duration")
                                Spacer()
                                Text(restLabel(defaultRestSeconds))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    } else {
                        LabeledContent("Rest Duration", value: "Program default")
                    }
                    NavigationLink("Weight Increments") {
                        WeightIncrementsView()
                    }
                    Picker("Switch Up My Program", selection: $programRefreshWeeks) {
                        Text("Never").tag(0)
                        ForEach(ProgramRefresh.cadenceOptions, id: \.self) { weeks in
                            Text("Every \(weeks) weeks").tag(weeks)
                        }
                    }
                    Toggle("Log RPE", isOn: $logRPE)
                    Picker("Program Variety", selection: $trainingVariety) {
                        ForEach(TrainingVariety.allCases) { variety in
                            Text(variety.displayName).tag(variety)
                        }
                    }
                    Toggle("Long Workout Reminder", isOn: $sessionReminderEnabled)
                    Toggle("Show Workout on Lock Screen", isOn: $liveActivityEnabled)
                    if restAlertsDenied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("Turn On Workout Alerts", systemImage: "bell.badge")
                        }
                    }
                } header: {
                    Text("Workout Settings")
                } footer: {
                    Text(workoutSettingsFooter)
                }
            }

            if dependencies.healthKitService.isAvailable {
                Section {
                    Toggle("Sync to Apple Health", isOn: healthSyncBinding)
                    Toggle("Show Apple Health Activity", isOn: healthActivityBinding)
                } header: {
                    Text("Apple Health")
                } footer: {
                    Text("Sync saves completed Hexbar workouts. Activity access shows workouts shared with Apple Health by connected apps, including Oura and iHealth, and stays on this device.")
                }
            }

            Section("Data & Privacy") {
                Toggle("Share Anonymous Beta Usage", isOn: $betaEventsEnabled)
                Text("Counts of taps and workouts, stored in Hexbar's own database to improve the beta. Never sent to Anthropic.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("AI Data Sharing", isOn: Binding(
                    get: { AIConsentManager.hasConsented },
                    set: { newValue in
                        if newValue {
                            AIConsentManager.recordConsent()
                        } else {
                            AIConsentManager.revokeConsent()
                        }
                    }
                ))

                if AIConsentManager.hasConsented {
                    Text("Training profile, injury data, recent session summaries, and your gym setups may be sent to Anthropic (Claude AI) when generating plans, adapting a workout to another gym, or running the weekly check-in.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("AI-powered program generation is disabled. You can still create manual programs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Help") {
                Button {
                    showingGettingStarted = true
                } label: {
                    Label("Getting Started Tutorial", systemImage: "questionmark.circle")
                }
            }

            Section {
                Button("Sign Out", role: .destructive) {
                    try? dependencies.authService.signOut()
                }
            }

            Section {
                Button("Delete Account", role: .destructive) {
                    showingDeleteConfirmation = true
                }
                .disabled(isDeletingAccount)
            } footer: {
                Text("Permanently removes your account, workout history, personal records, and all associated data. This cannot be undone.")
            }
        }
        .hexListBackground()
        .navigationTitle("Profile")
        .sheet(isPresented: $showingGettingStarted) {
            GettingStartedView()
        }
        .onAppear {
            if let profile = dependencies.authService.currentUser?.profile {
                defaultRestSeconds = profile.effectiveDefaultRestSeconds
                customRestEnabled = profile.defaultRestSeconds != nil
                programRefreshWeeks = profile.programRefreshWeeks ?? 0
                trainingVariety = profile.effectiveTrainingVariety
            }
        }
        .task {
            // Surface a Settings shortcut when the rest-end notification is
            // blocked — a denied prompt otherwise fails silently mid-workout.
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            restAlertsDenied = settings.authorizationStatus == .denied
        }
        .onChange(of: defaultRestSeconds) { _, newValue in
            guard customRestEnabled else { return }
            scheduleRestSave(newValue)
        }
        .onChange(of: sessionReminderEnabled) { _, enabled in
            SessionReminderScheduler.isEnabled = enabled
        }
        .onChange(of: liveActivityEnabled) { _, enabled in
            WorkoutLiveActivityController.isEnabled = enabled
        }
        .onChange(of: betaEventsEnabled) { _, enabled in
            BetaEventLogger.isEnabled = enabled
        }
        .onChange(of: programRefreshWeeks) { _, weeks in
            Task { await persistProgramRefresh(weeks) }
        }
        .onChange(of: trainingVariety) { _, variety in
            Task { await persistTrainingVariety(variety) }
        }
        .onChange(of: customRestEnabled) { _, enabled in
            // Toggling is a deliberate action — persist immediately rather
            // than debouncing, so a quick exit can't drop the change.
            saveRestTask?.cancel()
            let value = enabled ? defaultRestSeconds : nil
            saveRestTask = Task { await persistDefaultRest(value) }
        }
        .onDisappear {
            flushPendingRestSave()
        }
        .alert("Couldn't Save Setting", isPresented: Binding(
            get: { settingsError != nil },
            set: { if !$0 { settingsError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(settingsError ?? "")
        }
        .alert("Delete Account?", isPresented: $showingDeleteConfirmation) {
            Button("Continue", role: .destructive) {
                showingDeleteFinalConfirmation = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently delete your account and all data including workout history, personal records, body measurements, and programs. This action cannot be undone.")
        }
        .alert("Are you sure?", isPresented: $showingDeleteFinalConfirmation) {
            Button("Delete Everything", role: .destructive) {
                performAccountDeletion()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Last chance. All your data will be permanently deleted.")
        }
        .alert("Deletion Failed", isPresented: Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "An unknown error occurred.")
        }
        .overlay {
            if isDeletingAccount {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Deleting account...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
            }
        }
    }

    private var healthSyncBinding: Binding<Bool> {
        Binding(
            get: { dependencies.healthKitService.isSyncEnabled },
            set: { enabled in
                if enabled {
                    Task {
                        do {
                            try await dependencies.healthKitService.enableSync()
                        } catch {
                            settingsError = error.localizedDescription
                        }
                    }
                } else {
                    dependencies.healthKitService.disableSync()
                }
            }
        )
    }

    private var healthActivityBinding: Binding<Bool> {
        Binding(
            get: { dependencies.healthKitService.isActivityImportEnabled },
            set: { enabled in
                if enabled {
                    Task {
                        do {
                            try await dependencies.healthKitService.enableActivityImport()
                        } catch {
                            settingsError = error.localizedDescription
                        }
                    }
                } else {
                    dependencies.healthKitService.disableActivityImport()
                }
            }
        )
    }

    private var workoutSettingsFooter: String {
        var text = customRestEnabled
            ? "Your rest duration applies to every exercise, overriding the rest times in your program."
            : "Rest follows your program's per-exercise values, with 60s when an exercise doesn't specify one."
        text += " Program variety: \(trainingVariety.explanation)"
        if sessionReminderEnabled {
            text += " The reminder asks whether you're still training two hours into a workout, in case you forgot to finish it."
        }
        if liveActivityEnabled {
            text += " The Lock Screen and Dynamic Island show your current set and rest timer during a workout."
        }
        if programRefreshWeeks > 0 {
            text += " After \(programRefreshWeeks) weeks on one program, the dashboard offers to switch it up — it never changes your plan on its own."
        }
        if restAlertsDenied {
            text += " Notifications are off, so you won't be alerted when rest ends in the background or reminded about a long workout."
        }
        return text
    }

    private func restLabel(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        let remainder = seconds % 60
        return remainder == 0 ? "\(minutes)m" : "\(minutes)m \(remainder)s"
    }

    private func scheduleRestSave(_ seconds: Int?) {
        saveRestTask?.cancel()
        saveRestTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            await persistDefaultRest(seconds)
        }
    }

    /// Persists a debounced change right away (leaving the screen mid-debounce
    /// used to silently drop the new rest duration).
    private func flushPendingRestSave() {
        saveRestTask?.cancel()
        let value = customRestEnabled ? defaultRestSeconds : nil
        saveRestTask = Task { await persistDefaultRest(value) }
    }

    /// Stores the switch-it-up cadence; 0 ("Never") is stored as nil so the
    /// feature stays off for everyone who hasn't chosen one.
    private func persistProgramRefresh(_ weeks: Int) async {
        let value = weeks > 0 ? weeks : nil
        guard var profile = dependencies.authService.currentUser?.profile,
              profile.programRefreshWeeks != value else { return }
        profile.programRefreshWeeks = value
        do {
            try await dependencies.authService.updateProfile(profile)
        } catch {
            settingsError = "That setting couldn't be saved. Check your connection and try again."
            programRefreshWeeks = dependencies.authService.currentUser?.profile.programRefreshWeeks ?? 0
        }
    }

    /// Stores the variety preference new blocks and programs follow. Picking
    /// Balanced on a profile that never chose stays a no-op (nil already
    /// means Balanced).
    private func persistTrainingVariety(_ variety: TrainingVariety) async {
        guard var profile = dependencies.authService.currentUser?.profile,
              profile.effectiveTrainingVariety != variety else { return }
        profile.trainingVariety = variety
        do {
            try await dependencies.authService.updateProfile(profile)
        } catch {
            settingsError = "That setting couldn't be saved. Check your connection and try again."
            trainingVariety = dependencies.authService.currentUser?.profile.effectiveTrainingVariety ?? .balanced
        }
    }

    /// nil means "follow the program's rest values"; a value overrides them.
    private func persistDefaultRest(_ seconds: Int?) async {
        guard var profile = dependencies.authService.currentUser?.profile,
              profile.defaultRestSeconds != seconds else { return }
        profile.defaultRestSeconds = seconds
        do {
            try await dependencies.authService.updateProfile(profile)
        } catch {
            settingsError = "Your rest timer setting couldn't be saved. Check your connection and try again."
            if let saved = dependencies.authService.currentUser?.profile {
                defaultRestSeconds = saved.effectiveDefaultRestSeconds
                customRestEnabled = saved.defaultRestSeconds != nil
            }
        }
    }

    private func performAccountDeletion() {
        isDeletingAccount = true
        Task {
            do {
                try await dependencies.authService.deleteAccount()
            } catch {
                deleteError = error.localizedDescription
            }
            isDeletingAccount = false
        }
    }
}
