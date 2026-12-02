import { describe, expect, it } from "vite-plus/test";
import type { OrchestrationV2ThreadProjection, RunId } from "@t3tools/contracts";

import { deriveComposerTaskChecklist } from "./ComposerTaskChecklist.logic";

type Projection = Pick<OrchestrationV2ThreadProjection, "plans" | "runs">;

const run = (ordinal: number) => ({ id: `run-${ordinal}`, ordinal }) as Projection["runs"][number];
const todo = (
  id: string,
  runOrdinal: number,
  statuses: ReadonlyArray<"pending" | "running" | "completed">,
  status: "active" | "completed" | "superseded" = "active",
) =>
  ({
    id,
    kind: "todo_list",
    runId: `run-${runOrdinal}`,
    status,
    steps: statuses.map((stepStatus, index) => ({
      id: `${id}-${index}`,
      text: `Step ${index + 1}`,
      status: stepStatus,
    })),
  }) as unknown as Projection["plans"][number];
const active = (ordinal: number) => `run-${ordinal}` as RunId;

describe("deriveComposerTaskChecklist", () => {
  it("pins the newest list of the latest run while steps are open", () => {
    const checklist = deriveComposerTaskChecklist(
      {
        runs: [run(1), run(2)],
        plans: [todo("old", 1, ["pending"]), todo("new", 2, ["completed", "running", "pending"])],
      },
      null,
    );
    expect(checklist?.planId).toBe("new");
    expect(checklist?.done).toBe(1);
  });

  it("keeps a finished list only while its run still works", () => {
    const projection = { runs: [run(1)], plans: [todo("done", 1, ["completed", "completed"])] };
    expect(deriveComposerTaskChecklist(projection, active(1))?.done).toBe(2);
    expect(deriveComposerTaskChecklist(projection, null)).toBeNull();
  });

  it("drops a list once a newer run starts without it", () => {
    expect(
      deriveComposerTaskChecklist(
        { runs: [run(1), run(2)], plans: [todo("t", 1, ["pending"])] },
        active(2),
      ),
    ).toBeNull();
  });

  it("ignores superseded and empty lists", () => {
    expect(
      deriveComposerTaskChecklist(
        {
          runs: [run(1)],
          plans: [todo("gone", 1, ["pending"], "superseded"), todo("empty", 1, [])],
        },
        active(1),
      ),
    ).toBeNull();
    expect(deriveComposerTaskChecklist(null, null)).toBeNull();
  });
});
