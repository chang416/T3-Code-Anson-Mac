import type {
  OrchestrationV2PlanArtifact,
  OrchestrationV2PlanStep,
  OrchestrationV2ThreadProjection,
  RunId,
} from "@t3tools/contracts";

type TodoListPlan = Extract<OrchestrationV2PlanArtifact, { readonly kind: "todo_list" }>;

export interface ComposerTaskChecklist {
  readonly planId: TodoListPlan["id"];
  readonly steps: ReadonlyArray<OrchestrationV2PlanStep>;
  readonly done: number;
}

/**
 * The newest todo list, pinned above the composer while the latest run owns it and either
 * works or leaves steps open. Bounded projections keep that list, so paging never hides it.
 */
export function deriveComposerTaskChecklist(
  projection: Pick<OrchestrationV2ThreadProjection, "plans" | "runs"> | null,
  activeRunId: RunId | null,
): ComposerTaskChecklist | null {
  if (projection === null) return null;
  const runOrdinals = new Map(projection.runs.map((run) => [run.id, run.ordinal]));
  let latestRunOrdinal = -1;
  for (const run of projection.runs) latestRunOrdinal = Math.max(latestRunOrdinal, run.ordinal);
  let latest: TodoListPlan | undefined;
  let latestOrdinal = -1;
  for (const plan of projection.plans) {
    const ordinal = plan.runId === null ? undefined : runOrdinals.get(plan.runId);
    if (
      plan.kind === "todo_list" &&
      plan.status !== "superseded" &&
      ordinal !== undefined &&
      ordinal >= latestOrdinal
    ) {
      latest = plan;
      latestOrdinal = ordinal;
    }
  }
  // A newer run that never touched the list means the agent moved on.
  if (latest === undefined || latest.steps.length === 0 || latestOrdinal !== latestRunOrdinal) {
    return null;
  }
  const done = latest.steps.filter((step) => step.status === "completed").length;
  const live = activeRunId !== null && latest.runId === activeRunId;
  if (done === latest.steps.length && !live) return null;
  return { planId: latest.id, steps: latest.steps, done };
}
