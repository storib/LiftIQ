import SwiftUI

struct TemplateBrowserView: View {
    @Environment(AppDependencies.self) private var dependencies
    @State private var selectedTemplate: TemplateType?
    @State private var isGenerating = false
    @State private var errorMessage: String?
    @State private var showingAIConsent = false
    @State private var pendingTemplate: TemplateType?
    @State private var lastAttemptedTemplate: TemplateType?
    /// Why the new program looks the way it does; shown once it's saved.
    @State private var programNotes: String?

    var body: some View {
        List {
            ForEach(TemplateType.allCases) { template in
                Button {
                    selectedTemplate = template
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(template.displayName)
                                .font(.headline)
                            Spacer()
                            Text("\(template.recommendedDaysPerWeek)x/week")
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.liftAccent.opacity(0.1))
                                .clipShape(Capsule())
                        }
                        Text(template.description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .hexListBackground()
        .navigationTitle("Program Templates")
        .alert("Generate Program", isPresented: Binding(
            get: { selectedTemplate != nil },
            set: { if !$0 { selectedTemplate = nil } }
        )) {
            Button("Generate") {
                if let template = selectedTemplate {
                    requestGeneration(template: template)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let template = selectedTemplate {
                Text("Create a personalized \(template.displayName) program based on your profile?")
            }
        }
        .alert("Generation Failed", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("Retry") {
                if let template = lastAttemptedTemplate {
                    generatePlan(template: template)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("Your New Program Is Ready", isPresented: Binding(
            get: { programNotes != nil },
            set: { if !$0 { programNotes = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(programNotes ?? "")
        }
        .sheet(isPresented: $showingAIConsent) {
            AIConsentSheet(
                onAccept: {
                    showingAIConsent = false
                    if let template = pendingTemplate {
                        pendingTemplate = nil
                        generatePlan(template: template)
                    }
                },
                onDecline: {
                    showingAIConsent = false
                    pendingTemplate = nil
                }
            )
            .presentationDetents([.large])
        }
        .overlay {
            if isGenerating {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Generating your program...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("This usually takes about 30 seconds.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
            }
        }
    }

    private func requestGeneration(template: TemplateType) {
        if AIConsentManager.hasConsented {
            generatePlan(template: template)
        } else {
            pendingTemplate = template
            showingAIConsent = true
        }
    }

    private func generatePlan(template: TemplateType) {
        guard let profile = dependencies.authService.currentUser?.profile,
              let userId = dependencies.authService.currentUserId else { return }

        lastAttemptedTemplate = template
        isGenerating = true
        Task {
            do {
                // History lets the new program keep what worked in the last
                // one and follow the variety preference; nil for a new lifter.
                let history = await TrainingHistoryLoader.load(
                    workoutService: dependencies.workoutService,
                    exerciseService: dependencies.exerciseService,
                    userId: userId,
                    profile: profile,
                    currentPlanId: nil
                )
                let program = try await dependencies.aiService.generateProgram(
                    profile: profile,
                    templateType: template,
                    history: history
                )
                var plan = program.plan
                plan.userId = userId
                plan.isActive = true
                try await dependencies.workoutService.savePlan(plan)
                programNotes = Self.programNotesMessage(program.report)
            } catch {
                errorMessage = error.localizedDescription
            }
            isGenerating = false
        }
    }

    /// "Kept 8 exercises from your last program, 5 new." plus the reasons.
    /// Nil when there's nothing to say, so no alert appears.
    static func programNotesMessage(_ report: ProgramReport?) -> String? {
        guard let report else { return nil }
        var lines: [String] = []
        if let kept = report.keptFromPrevious, let fresh = report.newExercises {
            lines.append("Kept \(kept) \(kept == 1 ? "exercise" : "exercises") from your last program, \(fresh) new.")
        }
        lines += report.highlights
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }
}
