import { expect, it } from "@effect/vitest";
import * as NodeCrypto from "@effect/platform-node/NodeCrypto";
import * as NodeServices from "@effect/platform-node/NodeServices";
import { McpSchema } from "effect/ai";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Layer from "effect/Layer";
import * as Path from "effect/Path";

import * as ServerConfig from "../config.ts";
import {
  buildSpilledOutputPreview,
  DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES,
  MCP_TOOL_OUTPUT_SPILL_DIRNAME,
  resolveMcpToolOutputSpillBytes,
  spillOversizedCallToolResult,
  sweepExpiredSpillFiles,
} from "./McpToolOutputSpill.ts";

const testLayer = ServerConfig.layerTest(process.cwd(), { prefix: "t3-mcp-spill-test-" }).pipe(
  Layer.provideMerge(Layer.mergeAll(NodeServices.layer, NodeCrypto.layer)),
);

it("parses T3CODE_MCP_TOOL_OUTPUT_SPILL_BYTES with safe defaults", () => {
  expect(resolveMcpToolOutputSpillBytes({})).toBe(DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES);
  expect(resolveMcpToolOutputSpillBytes({ T3CODE_MCP_TOOL_OUTPUT_SPILL_BYTES: "0" })).toBe(0);
  expect(resolveMcpToolOutputSpillBytes({ T3CODE_MCP_TOOL_OUTPUT_SPILL_BYTES: "65536" })).toBe(
    65_536,
  );
  expect(resolveMcpToolOutputSpillBytes({ T3CODE_MCP_TOOL_OUTPUT_SPILL_BYTES: "-5" })).toBe(
    DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES,
  );
  expect(resolveMcpToolOutputSpillBytes({ T3CODE_MCP_TOOL_OUTPUT_SPILL_BYTES: "abc" })).toBe(
    DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES,
  );
});

it("builds head+tail previews without splitting UTF-16 surrogate pairs", () => {
  const short = "short text";
  expect(buildSpilledOutputPreview(short, { headChars: 20, tailChars: 20 })).toBe(short);

  const emojiPayload = `${"😀".repeat(20)}MIDDLE${"🎉".repeat(20)}`;
  const preview = buildSpilledOutputPreview(emojiPayload, { headChars: 5, tailChars: 5 });
  expect(preview.isWellFormed()).toBe(true);
  expect(preview).toContain("😀😀");
  expect(preview).toContain("🎉🎉");
  expect(preview).toContain("omitted: read full output from the saved file");
});

it.effect("keeps results below the threshold unchanged without writing files", () =>
  Effect.gen(function* () {
    const config = yield* ServerConfig.ServerConfig;
    const fs = yield* FileSystem.FileSystem;
    const path = yield* Path.Path;
    const original = new McpSchema.CallToolResult({
      isError: false,
      structuredContent: { ok: true, items: ["a", "b"] },
      content: [{ type: "text", text: JSON.stringify({ ok: true, items: ["a", "b"] }) }],
    });

    const processed = yield* spillOversizedCallToolResult("t3_thread_list", original);
    expect(processed).toBe(original);
    const spillDir = path.join(config.stateDir, MCP_TOOL_OUTPUT_SPILL_DIRNAME);
    expect(yield* fs.exists(spillDir)).toBe(false);
  }).pipe(Effect.provide(testLayer)),
);

it.effect(
  "spills oversized structured tool output to disk while preserving errors and images",
  () =>
    Effect.gen(function* () {
      const config = yield* ServerConfig.ServerConfig;
      const fs = yield* FileSystem.FileSystem;
      const path = yield* Path.Path;
      const bigRows = Array.from({ length: 1_200 }, (_, index) => ({
        index,
        line: `log line ${index}: ${"x".repeat(40)}`,
      }));
      const payload = { logs: bigRows, marker: "FINAL_TAIL_MARKER" };
      const png = new Uint8Array([1, 2, 3, 4]);
      const original = new McpSchema.CallToolResult({
        isError: true,
        structuredContent: payload,
        content: [
          { type: "text", text: JSON.stringify(payload) },
          { type: "image", data: png, mimeType: "image/png" },
        ],
      });

      const processed = yield* spillOversizedCallToolResult("ci_logs", original);
      expect(processed.isError).toBe(true);
      expect(processed.content).toHaveLength(2);
      expect(processed.content[1]).toEqual({ type: "image", data: png, mimeType: "image/png" });

      const summary = processed.structuredContent as {
        readonly spilledToFile: boolean;
        readonly tool: string;
        readonly outputPath: string;
        readonly totalBytes: number;
        readonly totalLines: number;
        readonly preview: string;
        readonly hint: string;
      };
      expect(summary.spilledToFile).toBe(true);
      expect(summary.tool).toBe("ci_logs");
      expect(
        summary.outputPath.startsWith(path.join(config.stateDir, MCP_TOOL_OUTPUT_SPILL_DIRNAME)),
      ).toBe(true);
      expect(summary.outputPath.endsWith(".json")).toBe(true);
      expect(summary.totalBytes).toBeGreaterThan(DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES);
      expect(summary.totalLines).toBeGreaterThan(1_200);
      expect(summary.preview).toContain("FINAL_TAIL_MARKER");
      expect(summary.hint).toContain(summary.outputPath);

      const diskContent = yield* fs.readFileString(summary.outputPath);
      expect(JSON.parse(diskContent)).toEqual(payload);
    }).pipe(Effect.provide(testLayer)),
);

it.effect("disables spilling when maxBytes is 0", () =>
  Effect.gen(function* () {
    const oversizedText = "a".repeat(DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES + 1024);
    const original = new McpSchema.CallToolResult({
      isError: false,
      content: [{ type: "text", text: oversizedText }],
    });
    const processed = yield* spillOversizedCallToolResult("preview_evaluate", original, {
      maxBytes: 0,
    });
    expect(processed).toBe(original);
  }).pipe(Effect.provide(testLayer)),
);

it.effect("gracefully returns the original result when ServerConfig or FileSystem is absent", () =>
  Effect.gen(function* () {
    const oversizedText = "b".repeat(DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES + 1024);
    const original = new McpSchema.CallToolResult({
      isError: false,
      content: [{ type: "text", text: oversizedText }],
    });
    const processed = yield* spillOversizedCallToolResult("ci_logs", original);
    expect(processed).toBe(original);
  }),
);

it.effect("sweeps spill files older than 24 hours while keeping recent files", () =>
  Effect.gen(function* () {
    const config = yield* ServerConfig.ServerConfig;
    const fs = yield* FileSystem.FileSystem;
    const path = yield* Path.Path;
    const dir = path.join(config.stateDir, MCP_TOOL_OUTPUT_SPILL_DIRNAME);
    yield* fs.makeDirectory(dir, { recursive: true });
    const sampleFile = path.join(dir, "sample-output.txt");
    yield* fs.writeFileString(sampleFile, "hello");
    const stat = yield* fs.stat(sampleFile);
    expect(stat.mtime._tag).toBe("Some");
    const mtimeMs = stat.mtime._tag === "Some" ? stat.mtime.value.getTime() : 0;

    expect(
      yield* sweepExpiredSpillFiles({
        dir,
        nowMs: mtimeMs + 60_000,
        fileSystem: fs,
        path,
      }),
    ).toBe(0);
    expect(yield* fs.exists(sampleFile)).toBe(true);

    expect(
      yield* sweepExpiredSpillFiles({
        dir,
        nowMs: mtimeMs + 24 * 60 * 60 * 1000 + 1_000,
        fileSystem: fs,
        path,
      }),
    ).toBe(1);
    expect(yield* fs.exists(sampleFile)).toBe(false);
  }).pipe(Effect.provide(testLayer)),
);
