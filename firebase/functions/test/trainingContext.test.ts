import { describe, it, expect } from "vitest";
import {
  buildChangeReport,
  buildProgramReport,
  collectAvoidedExerciseIds,
  diffWorkout,
  dropUnsupportedHighlights,
  dropUnverdictedWeightClaims,
  renderTrainingContext,
  repairAvoidedExercises,
  sanitizeHighlights,
} from "../src/trainingContext";
import { verifiedChangeReport } from "../src/modifyWorkout";
import {
  GenerateWorkoutPlanRequestSchema,
  ModifiedPlanResponseSchema,
  ModifyWorkoutRequestSchema,
  PerformanceSummarySchema,
  WorkoutPlanSchema,
  WorkoutTemplateSchema,
} from "../src/validators/schemas";
import { GENERATE_WORKOUT_PLAN_TOOL, SAVE_WORKOUT_PLAN_TOOL } from "../src/generateWorkoutPlan";
import { WORKOUT_GENERATION_SYSTEM_PROMPT } from "../src/prompts/workoutGeneration";
import { WORKOUT_MODIFICATION_SYSTEM_PROMPT } from "../src/prompts/workoutModification";

const slot = (id: string, exerciseId: string, extra: Record<string, unknown> = {}) => ({
  id,
  exerciseId,
  order: 1,
  sets: 3,
  repsMin: 8,
  repsMax: 12,
  restSeconds: 90,
  isOptional: false,
  ...extra,
});

const day = (id: string, dayNumber: number, groups: Array<{ id: string; exercises: unknown[] }>) =>
  WorkoutTemplateSchema.parse({
    id,
    planId: "plan-1",
    dayNumber,
    name: `Day ${dayNumber}`,
    targetMuscleGroups: ["chest"],
    estimatedDurationMinutes: 60,
    exerciseGroups: groups.map((g) => ({ groupType: "straight", ...g })),
  });

const summary = {
  windowWeeks: 12,
  weightUnit: "lb",
  sessionsCompleted: 30,
  plannedSessionsPerWeek: 3,
  averageSessionsPerWeek: 2.5,
  averageDifficulty: 3.4,
  difficultyRatings: 12,
  exercises: [
    { exerciseId: "bench-press", name: "Bench Press", sessions: 10, trend: "progressing" },
    { exerciseId: "bulgarian-split-squat", name: "Bulgarian Split Squat", sessions: 0, trend: "insufficientData" },
  ],
  slots: [
    {
      exerciseId: "bench-press", dayNumber: 1, repsMin: 3, repsMax: 5, sessions: 6,
      earlyBest: { weight: 185, reps: 5 }, recentBest: { weight: 195, reps: 5 },
      missedRepTargetSessions: 0, timesSkipped: 0, timesSwappedOut: 0,
    },
    {
      exerciseId: "bulgarian-split-squat", dayNumber: 4, repsMin: 8, repsMax: 12, sessions: 0,
      missedRepTargetSessions: 0, timesSkipped: 1, timesSwappedOut: 4, usualReplacementId: "reverse-lunge",
    },
  ],
  days: [{ dayNumber: 4, name: "Lower B", plannedMinutes: 60, averageActualMinutes: 72, sessions: 5 }],
  previousPrograms: [
    { name: "Upper/Lower", templateType: "upperLower", startedOn: "2026-09-01", exerciseIds: ["bench-press", "row"] },
  ],
};

describe("PerformanceSummarySchema", () => {
  it("accepts a realistic summary", () => {
    expect(PerformanceSummarySchema.safeParse(summary).success).toBe(true);
  });

  it("rejects unknown keys, so nothing unexpected rides along to the model", () => {
    expect(PerformanceSummarySchema.safeParse({ ...summary, email: "x@y.z" }).success).toBe(false);
  });

  it("rejects single-session weight snapshots on the per-exercise entry", () => {
    const withSnapshot = { ...summary, exercises: [{ ...summary.exercises[0], firstBest: { weight: 1, reps: 1 } }] };
    expect(PerformanceSummarySchema.safeParse(withSnapshot).success).toBe(false);
  });

  it("caps the number of exercises", () => {
    const many = Array.from({ length: 41 }, (_, i) => ({ ...summary.exercises[0], exerciseId: `ex-${i}` }));
    expect(PerformanceSummarySchema.safeParse({ ...summary, exercises: many }).success).toBe(false);
  });
});

describe("request schemas accept the optional training context", () => {
  const generation = {
    experienceLevel: "intermediate",
    goals: ["hypertrophy"],
    availableEquipment: ["barbell", "bench"],
    trainingDaysPerWeek: 4,
    sessionDurationMinutes: 60,
    templateType: "upperLower",
  };

  it("still accepts a request from an older app build", () => {
    const parsed = GenerateWorkoutPlanRequestSchema.parse(generation);
    expect(parsed.avoidedExerciseIds).toEqual([]);
    expect(parsed.performanceSummary).toBeUndefined();
  });

  it("accepts summary, variety and avoided exercises", () => {
    const parsed = GenerateWorkoutPlanRequestSchema.safeParse({
      ...generation,
      performanceSummary: summary,
      trainingVariety: "highVariety",
      avoidedExerciseIds: ["dips"],
    });
    expect(parsed.success).toBe(true);
  });

  it("rejects an unknown variety", () => {
    expect(
      GenerateWorkoutPlanRequestSchema.safeParse({ ...generation, trainingVariety: "random" }).success,
    ).toBe(false);
  });

  it("modifyWorkout accepts the same context", () => {
    const workout = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press")] }]);
    expect(
      ModifyWorkoutRequestSchema.safeParse({
        scope: "workout",
        instruction: "Refresh this day",
        workout,
        availableEquipment: ["barbell"],
        experienceLevel: "beginner",
        performanceSummary: summary,
        trainingVariety: "balanced",
        avoidedExerciseIds: ["dips"],
      }).success,
    ).toBe(true);
  });
});

describe("renderTrainingContext", () => {
  const names = new Map([["dips", "Dips"]]);

  it("renders nothing for an older request, keeping that prompt unchanged", () => {
    expect(renderTrainingContext({ avoidedExerciseIds: [] }, names)).toBe("");
  });

  it("names avoided exercises, the variety and the history", () => {
    const text = renderTrainingContext(
      { performanceSummary: PerformanceSummarySchema.parse(summary), trainingVariety: "consistent", avoidedExerciseIds: ["dips", "dips"] },
      names,
    );
    expect(text).toContain("## Variety Preference\nconsistent");
    expect(text.match(/\* dips \(Dips\)/g)).toHaveLength(1);
    expect(text).toContain("## Training History (last 12 weeks, weights in lb)");
    expect(text).toContain('"usualReplacementId":"reverse-lunge"');
  });
});

describe("system prompts stay byte-stable", () => {
  it("carry no per-user values (they sit inside the cached prefix)", () => {
    for (const prompt of [WORKOUT_GENERATION_SYSTEM_PROMPT, WORKOUT_MODIFICATION_SYSTEM_PROMPT]) {
      expect(prompt).not.toMatch(/\$\{/);
      expect(prompt).toContain("plateaued");
      // An example citing a first-vs-recent weight change gets copied
      // more faithfully than the rule against it.
      expect(prompt).not.toMatch(/from \d+ to \d+/);
      expect(prompt).toContain('only for a lift whose trend is "progressing" or "declining"');
    }
  });
});

describe("collectAvoidedExerciseIds", () => {
  const workout = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press"), slot("s2", "dips")] }]);

  it("flags an avoided exercise in a generated plan", () => {
    expect(collectAvoidedExerciseIds([workout], ["dips"])).toEqual(["dips"]);
  });

  it("lets a modification leave an existing one in place but not add one", () => {
    expect(collectAvoidedExerciseIds([workout], ["dips"], [workout])).toEqual([]);
    const before = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press")] }]);
    expect(collectAvoidedExerciseIds([workout], ["dips"], [before])).toEqual(["dips"]);
  });
});

describe("diffWorkout / buildChangeReport", () => {
  const original = day("d1", 1, [
    { id: "g1", exercises: [slot("s1", "bench-press")] },
    { id: "g2", exercises: [slot("s2", "bulgarian-split-squat")] },
    { id: "g3", exercises: [slot("s3", "fly")] },
    { id: "g4", exercises: [slot("s4", "curl")] },
  ]);

  it("counts retained, swapped (same slot id), re-prescribed, removed and added", () => {
    const modified = day("d1", 1, [
      { id: "g1", exercises: [slot("s1", "bench-press")] },
      { id: "g2", exercises: [slot("s2", "reverse-lunge")] },
      { id: "g3", exercises: [slot("s3", "fly", { repsMin: 12, repsMax: 15 })] },
      { id: "g5", exercises: [slot("new", "face-pull")] },
    ]);
    const { changes, retained } = diffWorkout(original, modified);
    expect(retained).toBe(2); // bench, fly
    expect(changes.map((c) => c.kind).sort()).toEqual(
      ["added", "prescriptionChanged", "removed", "swapped"],
    );
    expect(changes.find((c) => c.kind === "swapped")).toMatchObject({
      exerciseId: "reverse-lunge",
      previousExerciseId: "bulgarian-split-squat",
    });
  });

  it("reads a re-minted id in the same group as a swap, not add + remove", () => {
    const modified = day("d1", 1, [
      { id: "g1", exercises: [slot("s1", "bench-press")] },
      { id: "g2", exercises: [slot("minted", "reverse-lunge")] },
      { id: "g3", exercises: [slot("s3", "fly")] },
      { id: "g4", exercises: [slot("s4", "curl")] },
    ]);
    const { changes, retained } = diffWorkout(original, modified);
    expect(retained).toBe(3);
    expect(changes).toEqual([
      { kind: "swapped", dayNumber: 1, dayName: "Day 1", exerciseId: "reverse-lunge", previousExerciseId: "bulgarian-split-squat" },
    ]);
  });

  it("pairs a moved exercise by exercise id when its slot id changed", () => {
    const modified = day("d1", 1, [
      { id: "g9", exercises: [slot("x", "curl"), slot("s1", "bench-press"), slot("s2", "bulgarian-split-squat"), slot("s3", "fly")] },
    ]);
    expect(diffWorkout(original, modified)).toEqual({ changes: [], retained: 4 });
  });

  it("counts a whole removed or added day once", () => {
    const other = day("d2", 2, [{ id: "g1", exercises: [slot("t1", "row")] }]);
    const added = day("d3", 3, [{ id: "g1", exercises: [slot("u1", "squat")] }]);
    const report = buildChangeReport([original, other], [original, added], ["  Kept bench.  ", "", "x".repeat(300)]);
    expect(report.proposedChanges).toBe(2);
    expect(report.retainedExercises).toBe(4);
    expect(report.changes.map((c) => c.kind)).toEqual(["dayRemoved", "dayAdded"]);
    expect(report.highlights[0]).toBe("Kept bench.");
    expect(report.highlights).toHaveLength(2);
    expect(report.highlights[1].length).toBe(240);
  });

  it("reports zero changes for an identical plan", () => {
    expect(buildChangeReport([original], [original])).toEqual({
      proposedChanges: 0,
      retainedExercises: 4,
      highlights: [],
      changes: [],
    });
  });
});

describe("buildProgramReport", () => {
  const plan = WorkoutPlanSchema.parse({
    id: "p",
    userId: "u",
    name: "New",
    templateType: "upperLower",
    goal: "hypertrophy",
    weekCount: 6,
    currentWeek: 1,
    workoutsPerWeek: 1,
    workouts: [day("d1", 1, [{ id: "g1", exercises: [slot("a", "bench-press"), slot("b", "row"), slot("c", "fly")] }])],
    isActive: true,
    createdAt: "2026-12-13T00:00:00.000Z",
    aiGenerated: true,
  });

  it("counts distinct exercises kept from the previous program", () => {
    expect(buildProgramReport(plan, ["bench-press", "curl"], ["Kept bench."])).toEqual({
      keptFromPrevious: 1,
      newExercises: 2,
      highlights: ["Kept bench."],
    });
  });

  it("has no counts without a previous program", () => {
    expect(buildProgramReport(plan, null)).toMatchObject({ keptFromPrevious: null, newExercises: null });
  });
});

describe("tools and responses", () => {
  it("generation tool adds programNotes without changing the shared plan shape", () => {
    expect((GENERATE_WORKOUT_PLAN_TOOL.input_schema.properties as any).programNotes).toBeDefined();
    expect((SAVE_WORKOUT_PLAN_TOOL.input_schema.properties as any).programNotes).toBeUndefined();
    expect(GENERATE_WORKOUT_PLAN_TOOL.name).toBe(SAVE_WORKOUT_PLAN_TOOL.name);
  });

  it("a null or overlong highlight never fails an otherwise valid modification", () => {
    const plan = {
      id: "p", userId: "u", name: "P", templateType: "custom", goal: "strength",
      weekCount: 6, currentWeek: 1, workoutsPerWeek: 1,
      workouts: [day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press")] }])],
      isActive: true, createdAt: "2026-12-13T00:00:00.000Z", aiGenerated: true,
    };
    expect(ModifiedPlanResponseSchema.safeParse({ changeSummary: "x", highlights: null, plan }).success).toBe(true);
    expect(
      ModifiedPlanResponseSchema.safeParse({ changeSummary: "x", highlights: ["y".repeat(500)], plan }).success,
    ).toBe(true);
  });

  it("sanitizeHighlights drops blanks and caps at six", () => {
    expect(sanitizeHighlights(null)).toEqual([]);
    expect(sanitizeHighlights(Array.from({ length: 9 }, (_, i) => `line ${i}`))).toHaveLength(6);
  });
});

describe("dropUnsupportedHighlights", () => {
  const sources = [PerformanceSummarySchema.parse(summary), 4, 12];

  it("keeps lines whose numbers all come from the inputs", () => {
    const lines = [
      "Bench is progressing over the last 12 weeks, so it stays first.",
      "Your heavy bench went from 185 to 195 lb.",
      "Lower B runs 72 minutes against a 60-minute plan.",
      "No numbers at all here.",
    ];
    expect(dropUnsupportedHighlights(lines, sources)).toEqual(lines);
  });

  it("drops a line quoting a number the model made up", () => {
    expect(dropUnsupportedHighlights(["Your bench went from 135 to 150 lb."], sources)).toEqual([]);
    expect(dropUnsupportedHighlights(["Thursday runs 17 minutes over."], sources)).toEqual([]);
  });

  it("ignores digits inside ids, UUIDs and timestamps", () => {
    const plan = {
      id: "3f2a1c9e-1350-4b7d-8e2f-150000000000",
      createdAt: "2026-12-13T00:00:00.000Z",
      workouts: [{ id: "day-135", exerciseGroups: [{ exercises: [{ id: "x150", sets: 3, restSeconds: 90 }] }] }],
    };
    expect(dropUnsupportedHighlights(["Bench went from 135 to 150 lb."], [plan])).toEqual([]);
    expect(dropUnsupportedHighlights(["3 sets with 90 seconds of rest."], [plan])).toEqual([
      "3 sets with 90 seconds of rest.",
    ]);
  });

  it("reads thousands separators as one number", () => {
    expect(dropUnsupportedHighlights(["1,200 total reps"], [1200])).toEqual(["1,200 total reps"]);
  });
});

describe("repairAvoidedExercises", () => {
  const catalog = [
    { id: "dips", primaryMuscleGroup: "chest", movementPattern: "verticalPush", isCompound: true, equipment: ["bodyweight"] },
    { id: "push-up", primaryMuscleGroup: "chest", movementPattern: "horizontalPush", isCompound: true, equipment: ["bodyweight"] },
    { id: "db-press", primaryMuscleGroup: "chest", movementPattern: "horizontalPush", isCompound: true, equipment: ["dumbbell", "bench"] },
    { id: "bench-press", primaryMuscleGroup: "chest", movementPattern: "horizontalPush", isCompound: true, equipment: ["barbell", "bench"] },
    { id: "fly", primaryMuscleGroup: "chest", movementPattern: "isolation", isCompound: false, equipment: ["dumbbell"] },
    { id: "curl", primaryMuscleGroup: "biceps", movementPattern: "isolation", isCompound: false, equipment: ["dumbbell"] },
  ];
  const warmUps = [{ id: "w", percentageOf1RM: 0.5, reps: 8, label: "50%" }];

  it("swaps an avoided exercise for the closest allowed one not already in the day", () => {
    const workout = day("d1", 1, [
      { id: "g1", exercises: [slot("s1", "bench-press", { warmUpSets: warmUps })] },
      { id: "g2", exercises: [slot("s2", "db-press")] },
    ]);
    const result = repairAvoidedExercises([workout], ["bench-press"], catalog, catalog);
    expect(result?.replacements).toEqual([{ from: "bench-press", to: "push-up", dayNumber: 1 }]);
    const repairedSlot = result!.workouts[0].exerciseGroups[0].exercises[0];
    expect(repairedSlot.exerciseId).toBe("push-up");
    expect(repairedSlot.id).toBe("s1");
    expect(repairedSlot.warmUpSets).toBeNull(); // a push-up has no load to ramp
  });

  it("leaves an avoided exercise the original plan already had", () => {
    const workout = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "dips")] }]);
    expect(repairAvoidedExercises([workout], ["dips"], catalog, catalog, [workout])?.replacements).toEqual([]);
  });

  it("returns null when nothing can stand in", () => {
    const workout = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "curl")] }]);
    expect(repairAvoidedExercises([workout], ["curl"], catalog, catalog)).toBeNull();
  });

  it("repairs a plan where every attempt used avoided exercises", () => {
    // What the last attempt does: the plan survives with replacements and
    // no avoided id left in it.
    const workout = day("d1", 1, [
      { id: "g1", exercises: [slot("s1", "bench-press"), slot("s2", "dips")] },
    ]);
    const avoided = ["bench-press", "dips"];
    const allowed = catalog.filter((ex) => !avoided.includes(ex.id));
    const result = repairAvoidedExercises([workout], avoided, catalog, allowed);
    expect(result).not.toBeNull();
    expect(collectAvoidedExerciseIds(result!.workouts, avoided)).toEqual([]);
    expect(result!.workouts[0].exerciseGroups[0].exercises.map((e) => e.exerciseId)).toEqual(["db-press", "push-up"]);
  });
});

describe("verifiedChangeReport", () => {
  it("keeps the counts and drops highlights with invented numbers", () => {
    const before = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press")] }]);
    const after = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press", { sets: 4 })] }]);
    const report = verifiedChangeReport([before], [after], [
      "Bench goes to 4 sets.",
      "Bench went up 25 lb.",
    ], [PerformanceSummarySchema.parse(summary)]);
    expect(report.proposedChanges).toBe(1);
    expect(report.highlights).toEqual(["Bench goes to 4 sets."]);
  });
});

describe("dropUnverdictedWeightClaims", () => {
  const noisy = PerformanceSummarySchema.parse({
    ...summary,
    exercises: [
      ...summary.exercises,
      { exerciseId: "squat", name: "Squat", sessions: 8, trend: "unclear" },
    ],
    slots: [
      ...summary.slots,
      {
        exerciseId: "squat", dayNumber: 2, repsMin: 5, repsMax: 8, sessions: 8,
        earlyBest: { weight: 225, reps: 6 }, recentBest: { weight: 245, reps: 6 },
        missedRepTargetSessions: 0, timesSkipped: 0, timesSwappedOut: 0,
      },
    ],
  });

  it("drops a before/after weight for a lift whose trend is unclear", () => {
    // Both numbers are in the summary, so the number check alone keeps it.
    const line = "Your squat went from 225 to 245 lb.";
    expect(dropUnsupportedHighlights([line], [noisy])).toEqual([line]);
    expect(dropUnverdictedWeightClaims([line], noisy)).toEqual([]);
    expect(dropUnverdictedWeightClaims(["Squat is up to 245 lb."], noisy)).toEqual([]);
  });

  it("keeps weight claims for progressing lifts and lines without weights", () => {
    const lines = [
      "Your heavy bench went from 185 to 195 lb.",
      "Squat stays on day 2 with 5-8 reps.",
      "You've kept every squat set at 6+ reps.",
    ];
    expect(dropUnverdictedWeightClaims(lines, noisy)).toEqual(lines);
  });

  it("keeps a weight shared with a confidently trending lift", () => {
    const shared = PerformanceSummarySchema.parse({
      ...noisy,
      slots: noisy.slots.map((slot) =>
        slot.exerciseId === "squat" ? { ...slot, recentBest: { weight: 195, reps: 6 } } : slot),
    });
    expect(dropUnverdictedWeightClaims(["Bench reached 195 lb."], shared)).toEqual(["Bench reached 195 lb."]);
    expect(dropUnverdictedWeightClaims(["Squat went from 225 to 195 lb."], shared)).toEqual([]);
  });

  it("is a no-op without a summary", () => {
    expect(dropUnverdictedWeightClaims(["Squat went from 225 to 245 lb."], null))
      .toEqual(["Squat went from 225 to 245 lb."]);
  });
});

describe("verifiedChangeReport weight claims", () => {
  it("drops a before/after weight for a lift without a confident verdict", () => {
    const unclear = PerformanceSummarySchema.parse({
      ...summary,
      exercises: summary.exercises.map((ex) =>
        ex.exerciseId === "bench-press" ? { ...ex, trend: "unclear" } : ex),
    });
    const before = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press")] }]);
    const after = day("d1", 1, [{ id: "g1", exercises: [slot("s1", "bench-press", { sets: 4 })] }]);
    const lines = ["Bench goes to 4 sets.", "Your heavy bench went from 185 to 195 lb."];
    expect(verifiedChangeReport([before], [after], lines, [unclear], unclear).highlights)
      .toEqual(["Bench goes to 4 sets."]);
    expect(verifiedChangeReport([before], [after], lines, [PerformanceSummarySchema.parse(summary)],
      PerformanceSummarySchema.parse(summary)).highlights).toEqual(lines);
  });
});
