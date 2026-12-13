import { describe, it, expect } from "vitest";
import {
  buildChangeReport,
  buildProgramReport,
  collectAvoidedExerciseIds,
  diffWorkout,
  renderTrainingContext,
  sanitizeHighlights,
} from "../src/trainingContext";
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
  exercises: [
    {
      exerciseId: "bench-press",
      name: "Bench Press",
      sessions: 10,
      firstBest: { weight: 135, reps: 8 },
      recentBest: { weight: 150, reps: 8 },
      trend: "progressing",
      missedRepTargetSessions: 0,
      timesSkipped: 0,
      timesSwappedOut: 0,
    },
    {
      exerciseId: "bulgarian-split-squat",
      name: "Bulgarian Split Squat",
      sessions: 2,
      trend: "insufficientData",
      missedRepTargetSessions: 0,
      timesSkipped: 1,
      timesSwappedOut: 4,
      usualReplacementId: "reverse-lunge",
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
