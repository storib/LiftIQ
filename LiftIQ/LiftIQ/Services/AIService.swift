import Foundation
import FirebaseFunctions

/// Whether an AI modification rewrites the saved plan or just one session's
/// workout. Raw values match the modifyWorkout cloud function's scope enum.
enum AIModificationScope: String {
    case plan
    case workout
}

/// Which screen asked for an AI modification. Logged with the beta events so
/// "never tried it" and "tried it and it failed" can be told apart.
enum AIModifySource: String {
    case workoutExecution
    case planDetail
    case dayDetail
    case blockReview
    case programRefresh
    case coachSuggestion
    case adaptDifferentGym
}

/// Result of a modifyWorkout call: exactly one of plan/workout is set,
/// matching the requested scope.
struct AIWorkoutModification {
    let changeSummary: String
    let plan: WorkoutPlan?
    let workout: WorkoutTemplate?
    /// Server-computed counts and per-change reasons; nil from older servers.
    var report: PlanChangeReport? = nil
}

/// A newly generated program plus why it looks the way it does.
struct GeneratedProgram {
    let plan: WorkoutPlan
    /// Nil from older servers.
    let report: ProgramReport?
}

@MainActor
@Observable
final class AIService {
    private let functions = Functions.functions()
    private let betaEvents: any BetaEventLogging
    var isGenerating = false
    var error: String?

    init(betaEvents: any BetaEventLogging = NoopBetaEventLogger()) {
        self.betaEvents = betaEvents
    }

    func generateWorkoutPlan(profile: UserProfile, templateType: TemplateType) async throws -> WorkoutPlan {
        try await generateProgram(profile: profile, templateType: templateType, history: nil).plan
    }

    /// Generates a program that also takes the lifter's variety preference,
    /// avoided exercises and (when given) training history into account.
    func generateProgram(
        profile: UserProfile,
        templateType: TemplateType,
        history: TrainingSummary?
    ) async throws -> GeneratedProgram {
        isGenerating = true
        defer { isGenerating = false }

        let base: [String: Any] = [
            "experienceLevel": profile.experienceLevel.rawValue,
            "goals": profile.goals.map { $0.rawValue },
            "availableEquipment": profile.availableEquipment.map { $0.rawValue },
            "trainingDaysPerWeek": profile.trainingDaysPerWeek,
            "sessionDurationMinutes": profile.sessionDurationMinutes,
            "injuries": profile.injuries.map { ["bodyPart": $0.bodyPart, "severity": $0.severity, "notes": $0.notes] },
            "templateType": templateType.rawValue
        ]
        let context = try Self.trainingContext(profile: profile, history: history)

        let result = try await callWithContextFallback("generateWorkoutPlan", base: base, context: context)
        guard let json = result as? [String: Any],
              let jsonData = try? JSONSerialization.data(withJSONObject: json) else {
            throw AIServiceError.invalidResponse
        }
        let plan = try Self.makeDecoder().decode(WorkoutPlan.self, from: jsonData)
        return GeneratedProgram(plan: plan, report: Self.decodeOptional(ProgramReport.self, from: json["programReport"]))
    }

    /// Variety, avoided exercises and history ride along with generation and
    /// plan edits. Sorted and capped to the server's bounds.
    private static func trainingContext(profile: UserProfile, history: TrainingSummary?) throws -> [String: Any] {
        var context: [String: Any] = [
            "trainingVariety": profile.effectiveTrainingVariety.rawValue,
            "avoidedExerciseIds": Array(profile.avoidedExerciseIds.sorted().prefix(100))
        ]
        if let history {
            context["performanceSummary"] = try jsonObject(from: history)
        }
        return context
    }

    /// Calls with the training context; if the server rejects the request as
    /// invalid (a functions deploy older than this app, whose strict schema
    /// doesn't know the new fields), retries once without it so generation
    /// and edits keep working — just without the history.
    private func callWithContextFallback(_ name: String, base: [String: Any], context: [String: Any]) async throws -> Any {
        let callable = functions.httpsCallable(name)
        callable.timeoutInterval = 180
        do {
            return try await callable.call(base.merging(context) { current, _ in current }).data
        } catch {
            let ns = error as NSError
            guard !context.isEmpty,
                  ns.domain.lowercased().contains("functions"),
                  ns.code == FunctionsErrorCode.invalidArgument.rawValue else { throw error }
            // Expected only until the functions deploy; after it, this
            // firing means the summary itself was rejected and history is
            // being silently dropped.
            betaEvents.log("ai_context_fallback", ["function": name])
            return try await callable.call(base).data
        }
    }

    private static func decodeOptional<T: Decodable>(_ type: T.Type, from value: Any?) -> T? {
        guard let value, !(value is NSNull),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Asks the AI to modify an existing plan (scope .plan, permanent) or a
    /// single day (scope .workout, one session). The server validates every
    /// exercise against the user's equipment and preserves identity fields.
    func modifyWorkout(
        scope: AIModificationScope,
        instruction: String,
        plan: WorkoutPlan?,
        workout: WorkoutTemplate?,
        profile: UserProfile,
        source: AIModifySource,
        history: TrainingSummary? = nil
    ) async throws -> AIWorkoutModification {
        isGenerating = true
        defer { isGenerating = false }

        // Only the instruction's length is logged, never its text.
        let eventProps: [String: any Sendable] = [
            "source": source.rawValue,
            "scope": scope.rawValue,
            "instructionChars": instruction.count
        ]
        betaEvents.log("ai_modify_submitted", eventProps)
        let startedAt = Date()
        do {
            let modification = try await requestModification(
                scope: scope, instruction: instruction, plan: plan, workout: workout,
                profile: profile, history: history
            )
            var props = eventProps
            props["outcome"] = "success"
            props["seconds"] = Int(Date().timeIntervalSince(startedAt))
            betaEvents.log("ai_modify_result", props)
            return modification
        } catch {
            var props = eventProps
            props["outcome"] = "error"
            props["error"] = Self.errorCode(error)
            props["seconds"] = Int(Date().timeIntervalSince(startedAt))
            betaEvents.log("ai_modify_result", props)
            throw error
        }
    }

    /// Short, content-free classification of a failure for beta events:
    /// a Functions error code ("FIRFunctionsErrorDomain#13" = internal), a
    /// decode failure, or the response guard.
    nonisolated static func errorCode(_ error: Error) -> String {
        switch error {
        case AIServiceError.invalidResponse:
            return "invalidResponse"
        case is DecodingError:
            return "decoding"
        default:
            let ns = error as NSError
            return String("\(ns.domain)#\(ns.code)".prefix(64))
        }
    }

    private func requestModification(
        scope: AIModificationScope,
        instruction: String,
        plan: WorkoutPlan?,
        workout: WorkoutTemplate?,
        profile: UserProfile,
        history: TrainingSummary?
    ) async throws -> AIWorkoutModification {
        var data: [String: Any] = [
            "scope": scope.rawValue,
            "instruction": instruction,
            "availableEquipment": profile.availableEquipment.map { $0.rawValue },
            "injuries": profile.injuries.map { ["bodyPart": $0.bodyPart, "severity": $0.severity, "notes": $0.notes] },
            "experienceLevel": profile.experienceLevel.rawValue
        ]
        if let plan {
            data["plan"] = try Self.jsonObject(from: plan)
        }
        if let workout {
            data["workout"] = try Self.jsonObject(from: workout)
        }

        let context = try Self.trainingContext(profile: profile, history: history)
        let result = try await callWithContextFallback("modifyWorkout", base: data, context: context)
        guard let json = result as? [String: Any],
              let changeSummary = json["changeSummary"] as? String else {
            throw AIServiceError.invalidResponse
        }

        var modifiedPlan: WorkoutPlan?
        var modifiedWorkout: WorkoutTemplate?
        if let planJSON = json["plan"] {
            let planData = try JSONSerialization.data(withJSONObject: planJSON)
            modifiedPlan = try Self.makeDecoder().decode(WorkoutPlan.self, from: planData)
        }
        if let workoutJSON = json["workout"] {
            let workoutData = try JSONSerialization.data(withJSONObject: workoutJSON)
            modifiedWorkout = try Self.makeDecoder().decode(WorkoutTemplate.self, from: workoutData)
        }
        guard modifiedPlan != nil || modifiedWorkout != nil else {
            throw AIServiceError.invalidResponse
        }
        return AIWorkoutModification(
            changeSummary: changeSummary,
            plan: modifiedPlan,
            workout: modifiedWorkout,
            report: Self.decodeOptional(PlanChangeReport.self, from: json["changeReport"])
        )
    }

    /// Weekly check-in over a pre-built summary of the last two weeks.
    func generateWeeklyInsights(_ request: WeeklyInsightsRequest) async throws -> WeeklyInsights {
        isGenerating = true
        defer { isGenerating = false }

        guard let data = try Self.jsonObject(from: request) as? [String: Any] else {
            throw AIServiceError.invalidResponse
        }
        let callable = functions.httpsCallable("generateWeeklyInsights")
        callable.timeoutInterval = 60
        let result = try await callable.call(data)
        guard let json = result.data as? [String: Any],
              let jsonData = try? JSONSerialization.data(withJSONObject: json) else {
            throw AIServiceError.invalidResponse
        }
        return try JSONDecoder().decode(WeeklyInsights.self, from: jsonData)
    }

    /// Callable payloads are dictionaries; dates go out as ISO 8601 strings
    /// to satisfy the server's z.string().datetime() validation.
    private static func jsonObject(from value: some Encodable) throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()

            if let timestamp = try? container.decode(Double.self) {
                let seconds = timestamp > 10_000_000_000 ? timestamp / 1000 : timestamp
                return Date(timeIntervalSince1970: seconds)
            }

            let value = try container.decode(String.self)
            // Created per call: ISO8601DateFormatter statics on this @MainActor
            // class can't be touched from the nonisolated decoding closure.
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            if let date = fractional.date(from: value) ?? plain.date(from: value) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO 8601 date: \(value)"
            )
        }
        return decoder
    }

}

enum AIServiceError: LocalizedError {
    case invalidResponse
    case generationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Invalid response from AI service"
        case .generationFailed(let msg): return "Generation failed: \(msg)"
        }
    }
}
