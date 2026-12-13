import { z } from "zod";
import {
  PerformanceSummarySchema,
  TrainingVarietySchema,
  WorkoutPlanSchema,
  WorkoutTemplateSchema,
} from "./validators/schemas";

// Shared by generateWorkoutPlan and modifyWorkout: renders the lifter's
// training history, variety preference and avoided exercises into the USER
// message (never the cached system blocks — they are per-user), checks the
// model's output against the avoided list, and diffs a modified plan against
// the original so the app can say "4 changes proposed · 12 exercises kept"
// from facts rather than from the model's own count.

type PerformanceSummary = z.infer<typeof PerformanceSummarySchema>;
type TrainingVariety = z.infer<typeof TrainingVarietySchema>;
type Plan = z.infer<typeof WorkoutPlanSchema>;
type Workout = z.infer<typeof WorkoutTemplateSchema>;

export type TrainingContext = {
  performanceSummary?: PerformanceSummary | null;
  trainingVariety?: TrainingVariety | null;
  avoidedExerciseIds?: readonly string[];
};

const VARIETY_LABEL: Record<TrainingVariety, string> = {
  consistent: "consistent (keep exercises the same between blocks; change prescriptions, not movements)",
  balanced: "balanced (keep the productive main lifts; rotate about one accessory per day)",
  highVariety: "high variety (keep each day's main lift if it is progressing; rotate most accessories)",
};

// Pure and exported for tests. Returns "" when there is nothing to add, so a
// request from an older app renders exactly the prompt it always did.
export function renderTrainingContext(
  context: TrainingContext,
  exerciseNames: ReadonlyMap<string, string>,
): string {
  const sections: string[] = [];

  const variety = context.trainingVariety ?? null;
  if (variety) {
    sections.push(`## Variety Preference
${VARIETY_LABEL[variety]}`);
  }

  const avoided = [...new Set(context.avoidedExerciseIds ?? [])];
  if (avoided.length > 0) {
    const lines = avoided.map((id) => {
      const name = exerciseNames.get(id);
      return `  * ${id}${name ? ` (${name})` : ""}`;
    });
    sections.push(`## Exercises The Lifter Avoids
Never include these exercise IDs:
${lines.join("\n")}`);
  }

  const summary = context.performanceSummary ?? null;
  if (summary) {
    sections.push(`## Training History (last ${summary.windowWeeks} weeks, weights in ${summary.weightUnit})
${JSON.stringify(summary)}`);
  }

  return sections.join("\n\n");
}

// Exercise ids in `workouts` that the lifter avoids, excluding any that were
// already in `baseline` (a modification may leave an existing exercise in
// place; it may not introduce a new avoided one). Exported for tests.
export function collectAvoidedExerciseIds(
  workouts: readonly Workout[],
  avoidedIds: readonly string[],
  baseline: readonly Workout[] = [],
): string[] {
  if (avoidedIds.length === 0) return [];
  const avoided = new Set(avoidedIds);
  const existing = new Set(exerciseIdsIn(baseline));
  return [...new Set(exerciseIdsIn(workouts))].filter(
    (id) => avoided.has(id) && !existing.has(id),
  );
}

function exerciseIdsIn(workouts: readonly Workout[]): string[] {
  return workouts.flatMap((workout) =>
    workout.exerciseGroups.flatMap((group) => group.exercises.map((ex) => ex.exerciseId)),
  );
}

// Highlights/programNotes are display copy: trimmed, non-empty, at most six
// lines of 240 characters. Pure and exported for tests.
export function sanitizeHighlights(lines: readonly string[] | null | undefined): string[] {
  return (lines ?? [])
    .map((line) => line.trim())
    .filter((line) => line.length > 0)
    .map((line) => (line.length > 240 ? `${line.slice(0, 239).trimEnd()}…` : line))
    .slice(0, 6);
}

// Highlights are the model's words shown as facts, so a line quoting a
// number that is not a numeric value anywhere in what the model was given
// (the summary, the plans) or in the server's own counts is dropped rather
// than shown. Words
// like "four times" are not caught; digits are. Pure and exported for tests.
export function dropUnsupportedHighlights(
  lines: readonly string[],
  sources: readonly unknown[],
): string[] {
  // Only real numeric values count: digit runs inside ids, UUIDs and
  // timestamps would otherwise allow almost any number.
  const allowed = new Set<number>();
  const collect = (value: unknown): void => {
    if (typeof value === "number" && Number.isFinite(value)) {
      allowed.add(value);
      allowed.add(Math.round(value));
    } else if (Array.isArray(value)) {
      value.forEach(collect);
    } else if (value && typeof value === "object") {
      Object.values(value).forEach(collect);
    }
  };
  sources.forEach(collect);
  return lines.filter((line) =>
    [...line.replace(/(\d),(\d{3})/g, "$1$2").matchAll(/\d+(?:\.\d+)?/g)]
      .every((match) => allowed.has(Number(match[0]))),
  );
}

// The number check above cannot tell a fact from a claim: "bench went from
// 185 to 195" passes because both weights are in the summary, even when the
// lift's verdict is "unclear" and the gap is session noise (~10% per
// observation). The prompt forbids that, but highlights are shown as facts,
// so the server enforces it too: a line quoting the earlyBest/recentBest
// weight of a lift whose trend is not "progressing" or "declining" is
// dropped. A weight that is also a confidently trending lift's stays
// allowed. Only weights are checked — reps and counts are everywhere.
// Pure and exported for tests.
export function dropUnverdictedWeightClaims(
  lines: readonly string[],
  summary: PerformanceSummary | null | undefined,
): string[] {
  if (!summary) return [...lines];
  const confident = new Set(
    summary.exercises
      .filter((ex) => ex.trend === "progressing" || ex.trend === "declining")
      .map((ex) => ex.exerciseId),
  );
  const weightsOf = (filter: (id: string) => boolean): Set<number> => {
    const weights = new Set<number>();
    for (const slot of summary.slots) {
      if (!filter(slot.exerciseId)) continue;
      for (const best of [slot.earlyBest, slot.recentBest]) {
        if (best && best.weight > 0) {
          weights.add(best.weight);
          weights.add(Math.round(best.weight));
        }
      }
    }
    return weights;
  };
  const allowed = weightsOf((id) => confident.has(id));
  const unverdicted = [...weightsOf((id) => !confident.has(id))].filter((w) => !allowed.has(w));
  if (unverdicted.length === 0) return [...lines];
  const banned = new Set(unverdicted);
  return lines.filter((line) =>
    ![...line.replace(/(\d),(\d{3})/g, "$1$2").matchAll(/\d+(?:\.\d+)?/g)]
      .some((match) => banned.has(Number(match[0]))),
  );
}

// ---------------------------------------------------------------------------
// Avoided-exercise repair

export type CatalogExercise = {
  id: string;
  primaryMuscleGroup?: unknown;
  movementPattern?: unknown;
  isCompound?: unknown;
  equipment?: unknown;
};

const UNLOADED_EQUIPMENT = new Set(["bodyweight", "bands", "pullUpBar", "bench"]);

// Last-attempt safety net: rather than failing the whole request because the
// model kept an avoided exercise (likely in a small home gym), swap each one
// it introduced for the closest allowed exercise — same primary muscle,
// then same movement pattern, then same compound-ness — that isn't already
// in that workout. Returns null when some slot has no candidate at all, so
// the caller still fails honestly. Pure and exported for tests.
export function repairAvoidedExercises<W extends Workout>(
  workouts: readonly W[],
  avoidedIds: readonly string[],
  allExercises: readonly CatalogExercise[],
  allowedExercises: readonly CatalogExercise[],
  baseline: readonly Workout[] = [],
): { workouts: W[]; replacements: Array<{ from: string; to: string; dayNumber: number }> } | null {
  const avoided = new Set(avoidedIds);
  const existing = new Set(exerciseIdsIn(baseline));
  const byId = new Map(allExercises.map((ex) => [ex.id, ex]));
  const replacements: Array<{ from: string; to: string; dayNumber: number }> = [];

  const repaired: W[] = [];
  for (const workout of workouts) {
    const inWorkout = new Set(exerciseIdsIn([workout]));
    const groups = [];
    for (const group of workout.exerciseGroups) {
      const exercises = [];
      for (const slot of group.exercises) {
        if (!avoided.has(slot.exerciseId) || existing.has(slot.exerciseId)) {
          exercises.push(slot);
          continue;
        }
        const original = byId.get(slot.exerciseId);
        const candidate = allowedExercises
          .filter((ex) =>
            !avoided.has(ex.id) &&
            !inWorkout.has(ex.id) &&
            original !== undefined &&
            ex.primaryMuscleGroup === original.primaryMuscleGroup)
          .map((ex) => ({
            ex,
            score: (ex.movementPattern === original?.movementPattern ? 2 : 0) +
              (ex.isCompound === original?.isCompound ? 1 : 0),
          }))
          .sort((a, b) => b.score - a.score || (a.ex.id < b.ex.id ? -1 : a.ex.id > b.ex.id ? 1 : 0))[0]?.ex;
        if (!candidate) return null;
        inWorkout.add(candidate.id);
        replacements.push({ from: slot.exerciseId, to: candidate.id, dayNumber: workout.dayNumber });
        const unloaded = Array.isArray(candidate.equipment) &&
          candidate.equipment.every((eq) => typeof eq === "string" && UNLOADED_EQUIPMENT.has(eq));
        exercises.push({ ...slot, exerciseId: candidate.id, warmUpSets: unloaded ? null : slot.warmUpSets });
      }
      groups.push({ ...group, exercises });
    }
    repaired.push({ ...workout, exerciseGroups: groups });
  }
  return { workouts: repaired, replacements };
}

// ---------------------------------------------------------------------------
// Change report

export type PlanChangeKind =
  | "swapped"
  | "added"
  | "removed"
  | "prescriptionChanged"
  | "dayAdded"
  | "dayRemoved";

export type PlanChange = {
  kind: PlanChangeKind;
  dayNumber: number;
  dayName: string;
  exerciseId?: string;
  previousExerciseId?: string;
};

export type ChangeReport = {
  proposedChanges: number;
  retainedExercises: number;
  highlights: string[];
  changes: PlanChange[];
};

const MAX_REPORTED_CHANGES = 60;

type Slot = Workout["exerciseGroups"][number]["exercises"][number] & { groupId: string };

function slotsOf(workout: Workout): Slot[] {
  return workout.exerciseGroups.flatMap((group) =>
    group.exercises.map((ex) => ({ ...ex, groupId: group.id })),
  );
}

function prescriptionChanged(a: Slot, b: Slot): boolean {
  return a.sets !== b.sets || a.repsMin !== b.repsMin || a.repsMax !== b.repsMax;
}

// Diffs one day. Slots pair by planned-exercise id first (the prompt asks the
// model to keep ids of unchanged objects), then by exercise id, then any
// leftover removed/added pair sharing a group id is read as a swap — the
// model sometimes re-mints the id of a slot it replaced. Pure.
export function diffWorkout(
  original: Workout,
  modified: Workout,
): { changes: PlanChange[]; retained: number } {
  const day = { dayNumber: modified.dayNumber, dayName: modified.name };
  const before = slotsOf(original);
  const after = slotsOf(modified);
  const unmatchedBefore = new Map(before.map((slot) => [slot.id, slot]));
  const changes: PlanChange[] = [];
  let retained = 0;
  const unmatchedAfter: Slot[] = [];

  const pair = (old: Slot, now: Slot) => {
    unmatchedBefore.delete(old.id);
    if (old.exerciseId !== now.exerciseId) {
      changes.push({ kind: "swapped", ...day, exerciseId: now.exerciseId, previousExerciseId: old.exerciseId });
      return;
    }
    retained += 1;
    if (prescriptionChanged(old, now)) {
      changes.push({ kind: "prescriptionChanged", ...day, exerciseId: now.exerciseId });
    }
  };

  for (const slot of after) {
    const byId = unmatchedBefore.get(slot.id);
    if (byId) pair(byId, slot);
    else unmatchedAfter.push(slot);
  }
  const stillAdded: Slot[] = [];
  for (const slot of unmatchedAfter) {
    const byExercise = [...unmatchedBefore.values()].find((old) => old.exerciseId === slot.exerciseId);
    if (byExercise) pair(byExercise, slot);
    else stillAdded.push(slot);
  }
  for (const slot of stillAdded) {
    const sameGroup = [...unmatchedBefore.values()].find((old) => old.groupId === slot.groupId);
    if (sameGroup) {
      pair(sameGroup, slot);
    } else {
      changes.push({ kind: "added", ...day, exerciseId: slot.exerciseId });
    }
  }
  for (const old of unmatchedBefore.values()) {
    changes.push({ kind: "removed", ...day, exerciseId: old.exerciseId });
  }
  return { changes, retained };
}

// Days pair by id (normalizeModifiedPlan has already reclaimed original ids
// by dayNumber). A day that disappears is one change, not one per exercise.
export function buildChangeReport(
  originalWorkouts: readonly Workout[],
  modifiedWorkouts: readonly Workout[],
  highlights: readonly string[] = [],
): ChangeReport {
  const originalById = new Map(originalWorkouts.map((w) => [w.id, w]));
  const changes: PlanChange[] = [];
  let retained = 0;

  for (const workout of modifiedWorkouts) {
    const original = originalById.get(workout.id);
    if (!original) {
      changes.push({ kind: "dayAdded", dayNumber: workout.dayNumber, dayName: workout.name });
      continue;
    }
    originalById.delete(workout.id);
    const diff = diffWorkout(original, workout);
    changes.push(...diff.changes);
    retained += diff.retained;
  }
  for (const removed of originalById.values()) {
    changes.push({ kind: "dayRemoved", dayNumber: removed.dayNumber, dayName: removed.name });
  }

  changes.sort((a, b) => a.dayNumber - b.dayNumber);
  return {
    proposedChanges: changes.length,
    retainedExercises: retained,
    highlights: sanitizeHighlights(highlights),
    changes: changes.slice(0, MAX_REPORTED_CHANGES),
  };
}

// For a brand-new program: how much of the previous program carries over,
// counted by distinct exercise. Nil when there is no previous program.
export function buildProgramReport(
  plan: Plan,
  previousExerciseIds: readonly string[] | null,
  programNotes: readonly string[] = [],
): { keptFromPrevious: number | null; newExercises: number | null; highlights: string[] } {
  const highlights = sanitizeHighlights(programNotes);
  if (!previousExerciseIds || previousExerciseIds.length === 0) {
    return { keptFromPrevious: null, newExercises: null, highlights };
  }
  const previous = new Set(previousExerciseIds);
  const current = new Set(exerciseIdsIn(plan.workouts));
  let kept = 0;
  for (const id of current) if (previous.has(id)) kept += 1;
  return { keptFromPrevious: kept, newExercises: current.size - kept, highlights };
}
