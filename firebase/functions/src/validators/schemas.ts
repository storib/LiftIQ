import { z } from "zod";

export const MuscleGroupSchema = z.enum([
  "chest", "back", "shoulders", "biceps", "triceps", "forearms",
  "quads", "hamstrings", "glutes", "calves", "core",
  "traps", "lats", "rearDelts", "sideDelts", "frontDelts",
]);

export const EquipmentSchema = z.enum([
  "barbell", "dumbbell", "cables", "machines", "bodyweight",
  "bands", "kettlebell", "smithMachine", "pullUpBar", "bench", "ezBar",
]);

export const ExperienceLevelSchema = z.enum([
  "beginner", "intermediate", "advanced",
]);

export const GoalSchema = z.enum([
  "strength", "hypertrophy", "endurance", "generalFitness",
]);

export const GroupTypeSchema = z.enum([
  "straight", "superset", "triset", "circuit", "dropSet",
]);

export const MovementPatternSchema = z.enum([
  "horizontalPush", "horizontalPull", "verticalPush", "verticalPull",
  "hipHinge", "squat", "lunge", "isolation", "carry", "core",
]);

export const TemplateTypeSchema = z.enum([
  "ppl", "upperLower", "fullBody", "broSplit", "custom",
]);

export const InjurySchema = z.object({
  bodyPart: z.string().min(1).max(100),
  severity: z.string().min(1).max(50),
  notes: z.string().max(500),
}).strict();

// How much a new block or program should change between blocks. Stored on
// the client profile; "balanced" when absent.
export const TrainingVarietySchema = z.enum(["consistent", "balanced", "highVariety"]);

// One lift as the lifter would read it: weight already in the display unit
// named by the summary's weightUnit, reps as logged.
const PerformanceSetSchema = z.object({
  weight: z.number().min(0).max(2000),
  reps: z.number().int().min(0).max(300),
}).strict();

// Per-exercise strength direction over the summary window. `trend` is the
// client's StrengthTrend verdict (e1RM normalizes across rep ranges, so one
// verdict per exercise is sound) — a statistically gated call (~90%
// one-sided); "unclear" is the expected answer and is not a plateau.
export const ExercisePerformanceSchema = z.object({
  exerciseId: z.string().min(1).max(200),
  name: z.string().min(1).max(120),
  sessions: z.number().int().min(0).max(500),
  trend: z.enum(["progressing", "declining", "unclear", "insufficientData"]),
}).strict();

// Per plan slot (exercise on one day of the plan being reviewed), so the
// model knows WHICH day's prescription a signal belongs to: heavy and
// volume days of one lift are separate entries. earlyBest/recentBest are
// the best set (by e1RM) of the slot's first and last three sessions —
// only sent with at least four sessions, never single-session snapshots.
export const SlotPerformanceSchema = z.object({
  exerciseId: z.string().min(1).max(200),
  dayNumber: z.number().int().min(1).max(14),
  repsMin: z.number().int().min(1).max(300),
  repsMax: z.number().int().min(1).max(300),
  sessions: z.number().int().min(0).max(500),
  earlyBest: PerformanceSetSchema.nullable().optional(),
  recentBest: PerformanceSetSchema.nullable().optional(),
  missedRepTargetSessions: z.number().int().min(0).max(500),
  timesSkipped: z.number().int().min(0).max(500),
  timesSwappedOut: z.number().int().min(0).max(500),
  usualReplacementId: z.string().min(1).max(200).nullable().optional(),
}).strict();

export const DayPerformanceSchema = z.object({
  dayNumber: z.number().int().min(1).max(14),
  name: z.string().min(1).max(120),
  plannedMinutes: z.number().int().min(0).max(600),
  averageActualMinutes: z.number().int().min(0).max(600),
  sessions: z.number().int().min(1).max(500),
}).strict();

export const ProgramHistoryEntrySchema = z.object({
  name: z.string().min(1).max(120),
  templateType: TemplateTypeSchema,
  startedOn: z.string().min(8).max(40),
  exerciseIds: z.array(z.string().min(1).max(200)).max(80),
}).strict();

// The training summary that lets generation and block refreshes learn from
// what the lifter actually did. Every field is aggregate; no names, dates of
// birth or body measurements. Sent only with AI consent v5+.
export const PerformanceSummarySchema = z.object({
  windowWeeks: z.number().int().min(1).max(26),
  weightUnit: z.enum(["kg", "lb"]),
  sessionsCompleted: z.number().int().min(0).max(2000),
  plannedSessionsPerWeek: z.number().int().min(1).max(7).nullable().optional(),
  averageSessionsPerWeek: z.number().min(0).max(14),
  averageDifficulty: z.number().min(1).max(5).nullable().optional(),
  // How many sessions carry a difficulty rating — two "Brutal" ratings are
  // not a pattern.
  difficultyRatings: z.number().int().min(0).max(2000),
  averageRPE: z.number().min(1).max(10).nullable().optional(),
  exercises: z.array(ExercisePerformanceSchema).max(40),
  slots: z.array(SlotPerformanceSchema).max(60),
  days: z.array(DayPerformanceSchema).max(7),
  previousPrograms: z.array(ProgramHistoryEntrySchema).max(3),
}).strict();

// Optional context both plan generation and modification accept. All three
// are optional so older app builds keep working unchanged.
const TrainingContextFields = {
  performanceSummary: PerformanceSummarySchema.nullable().optional(),
  trainingVariety: TrainingVarietySchema.nullable().optional(),
  avoidedExerciseIds: z.array(z.string().min(1).max(200)).max(100).optional().default([]),
};

export const GenerateWorkoutPlanRequestSchema = z.object({
  experienceLevel: ExperienceLevelSchema,
  goals: z.array(GoalSchema).min(1).max(4),
  availableEquipment: z.array(EquipmentSchema).min(1).max(11),
  trainingDaysPerWeek: z.number().int().min(1).max(7),
  sessionDurationMinutes: z.number().int().min(20).max(180),
  injuries: z.array(InjurySchema).max(20).optional().default([]),
  templateType: TemplateTypeSchema,
  ...TrainingContextFields,
}).strict();

// Field names/shapes match what AIService.swift sends for suggestExerciseSwap:
// currentExercise {id, name, primaryMuscle, movementPattern}, availableEquipment
// raw values, and the workout's other exercise IDs.
export const ExerciseSwapRequestSchema = z.object({
  currentExercise: z.object({
    id: z.string().min(1).max(200),
    name: z.string().min(1).max(200),
    primaryMuscle: MuscleGroupSchema,
    movementPattern: MovementPatternSchema,
  }).strict(),
  availableEquipment: z.array(EquipmentSchema).min(1).max(11),
  otherExercisesInWorkout: z.array(z.string().min(1).max(200)).max(30),
}).strict();

export const ExerciseSwapSuggestionSchema = z.object({
  exerciseId: z.string().min(1).max(200),
  rationale: z.string().min(1).max(500),
}).strict();

// Shape of the forced save_exercise_swaps tool input.
export const ExerciseSwapResponseSchema = z.object({
  suggestions: z.array(ExerciseSwapSuggestionSchema).min(1).max(5),
}).strict();

// One data point of exercise history, mirroring the ProgressRecord fields the
// client stores per exercise/session. There is no client caller of
// analyzePlateau today; this bounds the shape for when one is added.
export const PlateauHistoryEntrySchema = z.object({
  date: z.string().min(1).max(40),
  estimated1RM: z.number().min(0).max(1000),
  bestSetWeight: z.number().min(0).max(1000),
  bestSetReps: z.number().int().min(0).max(100),
  totalVolume: z.number().min(0).max(1000000),
  totalSets: z.number().int().min(0).max(100),
  rpe: z.number().min(0).max(10).optional(),
}).strict();

export const PlateauUserProfileSchema = z.object({
  experienceLevel: ExperienceLevelSchema,
  goals: z.array(GoalSchema).min(1).max(4),
  trainingDaysPerWeek: z.number().int().min(1).max(7).optional(),
  bodyWeightKg: z.number().min(20).max(500).optional(),
}).strict();

export const PlateauAnalysisRequestSchema = z.object({
  exercise: z.string().min(1).max(200),
  history: z.array(PlateauHistoryEntrySchema).min(1).max(30),
  userProfile: PlateauUserProfileSchema,
  currentProgramWeek: z.number().int().min(1).max(52),
}).strict();

export const PlannedExerciseSchema = z.object({
  id: z.string(),
  exerciseId: z.string(),
  order: z.number().int(),
  sets: z.number().int().min(1).max(10),
  // Overloaded field: reps for ordinary lifts, SECONDS HELD for isometric
  // holds (the plan carries no seconds field — see HoldPrescription on the
  // client). The ceiling must therefore clear a long plank, not a rep count;
  // the prompt is what keeps actual rep ranges sane per goal.
  repsMin: z.number().int().min(1).max(300),
  repsMax: z.number().int().min(1).max(300),
  rirTarget: z.number().int().nullable().optional(),
  rpeTarget: z.number().nullable().optional(),
  restSeconds: z.number().int().min(0).max(600),
  warmUpSets: z.array(z.object({
    id: z.string(),
    percentageOf1RM: z.number(),
    reps: z.number().int(),
    label: z.string(),
  })).nullable().optional(),
  notes: z.string().nullable().optional(),
  isOptional: z.boolean(),
}).refine((exercise) => exercise.repsMax >= exercise.repsMin, {
  message: "repsMax must be greater than or equal to repsMin",
  path: ["repsMax"],
});

export const ExerciseGroupSchema = z.object({
  id: z.string(),
  groupType: GroupTypeSchema,
  exercises: z.array(PlannedExerciseSchema),
  restBetweenRoundsSeconds: z.number().int().nullable().optional(),
});

export const WorkoutTemplateSchema = z.object({
  id: z.string(),
  planId: z.string(),
  dayNumber: z.number().int(),
  name: z.string(),
  targetMuscleGroups: z.array(MuscleGroupSchema),
  estimatedDurationMinutes: z.number().int(),
  exerciseGroups: z.array(ExerciseGroupSchema),
  notes: z.string().nullable().optional(),
});

export const WorkoutPlanSchema = z.object({
  id: z.string(),
  userId: z.string(),
  name: z.string(),
  templateType: TemplateTypeSchema,
  goal: GoalSchema,
  weekCount: z.number().int().min(1).max(16),
  currentWeek: z.number().int().min(1),
  workoutsPerWeek: z.number().int().min(1).max(7),
  workouts: z.array(WorkoutTemplateSchema),
  deloadWeek: z.number().int().nullable().optional(),
  isActive: z.boolean(),
  createdAt: z.string().datetime(),
  aiGenerated: z.boolean(),
  aiPromptContext: z.string().nullable().optional(),
  // Training-block boundaries stamped by the client ("Keep going" on the
  // block review). Zod strips unknown keys, so these must be declared or a
  // plan-scope AI edit would silently drop them and resurrect the review.
  blockStartedAt: z.string().datetime().nullable().optional(),
  blockNumber: z.number().int().min(1).nullable().optional(),
  // Same reason: the "switch it up" card's snooze stamp must survive an AI
  // edit, or dismissing it would be undone by the next plan-scope change.
  refreshPromptedAt: z.string().datetime().nullable().optional(),
});

// modifyWorkout request: scope "plan" edits the whole plan permanently
// (requires `plan`); scope "workout" edits one day for a single session
// (requires `workout`; `plan` may ride along as optional context).
export const ModifyWorkoutRequestSchema = z.object({
  scope: z.enum(["plan", "workout"]),
  instruction: z.string().min(1).max(1000),
  plan: WorkoutPlanSchema.nullable().optional(),
  workout: WorkoutTemplateSchema.nullable().optional(),
  availableEquipment: z.array(EquipmentSchema).min(1).max(11),
  injuries: z.array(InjurySchema).max(20).optional().default([]),
  experienceLevel: ExperienceLevelSchema,
  ...TrainingContextFields,
}).strict().refine(
  (req) => (req.scope === "plan" ? !!req.plan : !!req.workout),
  { message: "scope 'plan' requires plan; scope 'workout' requires workout" },
);

// Forced tool inputs for modifyWorkout.
// `highlights` are the model's one-line reasons ("You've swapped split
// squats for reverse lunges four times, so lunges are now in the plan").
// Optional so a response without them still applies; the counts the app
// shows are computed by the server from the diff, never by the model.
// Lenient on purpose (sanitizeHighlights trims and caps them): a long or
// null highlight must never fail a plan that is otherwise valid.
const HighlightsSchema = z.array(z.string().max(2000)).max(20).nullable().optional();

export const ModifiedPlanResponseSchema = z.object({
  changeSummary: z.string().min(1).max(2000),
  highlights: HighlightsSchema,
  plan: WorkoutPlanSchema,
}).strict();

export const ModifiedWorkoutResponseSchema = z.object({
  changeSummary: z.string().min(1).max(2000),
  highlights: HighlightsSchema,
  workout: WorkoutTemplateSchema,
}).strict();

// generateWorkoutPlan's tool input carries the plan plus optional
// programNotes; this pulls the notes out without touching plan parsing.
export const ProgramNotesSchema = z.object({
  programNotes: HighlightsSchema,
}).passthrough();

export const PlateauAnalysisSchema = z.object({
  isPlateaued: z.boolean(),
  confidence: z.enum(["high", "medium", "low"]),
  analysis: z.string(),
  recommendation: z.enum(["deload", "swap", "repSchemeChange", "volumeAdjust", "techniqueFocus"]),
  details: z.string(),
});

// Weekly check-in request: two weeks of session summaries plus top sets
// for up to ten lifts, already in the user's display unit. No body weight,
// no per-set RPE; "difficulty" is the 1-5 post-workout rating.
const WeekSummarySchema = z.object({
  weekStart: z.string().min(8).max(40),
  sessionsCompleted: z.number().int().min(0).max(14),
  totalVolume: z.number().min(0).max(2_000_000),
  distinctDays: z.number().int().min(0).max(7),
  prCount: z.number().int().min(0).max(200),
  averageDifficulty: z.number().min(1).max(5).nullable().optional(),
}).strict();

const LiftWeekSchema = z.object({
  weight: z.number().min(0).max(2000),
  reps: z.number().int().min(0).max(100),
}).strict();

export const WeeklyInsightsRequestSchema = z.object({
  weightUnit: z.enum(["kg", "lb"]),
  plannedSessionsPerWeek: z.number().int().min(1).max(7).nullable().optional(),
  goal: GoalSchema.nullable().optional(),
  experienceLevel: ExperienceLevelSchema.nullable().optional(),
  lastWeek: WeekSummarySchema,
  priorWeek: WeekSummarySchema.nullable().optional(),
  lifts: z.array(z.object({
    name: z.string().min(1).max(120),
    lastWeek: LiftWeekSchema,
    priorWeek: LiftWeekSchema.nullable().optional(),
  }).strict()).max(10),
}).strict();

export const WeeklyInsightsSchema = z.object({
  insights: z.array(z.string().min(1).max(300)).min(3).max(5),
  actionItem: z.string().min(1).max(400),
  overallRating: z.enum(["great", "good", "needsAttention"]),
}).strict();
