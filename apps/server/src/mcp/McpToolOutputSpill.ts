import * as Clock from "effect/Clock";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Option from "effect/Option";
import * as Path from "effect/Path";
import * as SecureRandom from "effect/crypto/SecureRandom";
import { McpSchema } from "effect/ai";

import * as ServerConfig from "../config.ts";

export const DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES = 32_768;
export const MCP_TOOL_OUTPUT_SPILL_DIRNAME = "tool-outputs";

const DEFAULT_PREVIEW_HEAD_CHARS = 2_000;
const DEFAULT_PREVIEW_TAIL_CHARS = 1_500;
const SPILL_FILE_MAX_AGE_MS = 24 * 60 * 60 * 1000;
const SPILL_SWEEP_INTERVAL_MS = 30 * 60 * 1000;

const lastSweepAtByDir = new Map<string, number>();

let spillSequence = 0;
const nextSpillFallbackId = () => {
  spillSequence = (spillSequence + 1) >>> 0;
  return `s${spillSequence.toString(36).padStart(7, "0")}`;
};

export interface SpilledOutputFile {
  readonly path: string;
  readonly bytes: number;
  readonly lines: number;
}

export interface SpillServicesContext {
  readonly serverConfig?: ServerConfig.ServerConfig["Service"] | undefined;
  readonly fileSystem?: FileSystem.FileSystem | undefined;
  readonly path?: Path.Path | undefined;
  readonly secureRandom?: SecureRandom.SecureRandom["Service"] | undefined;
}

export function resolveMcpToolOutputSpillBytes(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.T3CODE_MCP_TOOL_OUTPUT_SPILL_BYTES?.trim();
  if (!raw) return DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES;
  if (raw === "0") return 0;
  if (/^[1-9]\d*$/u.test(raw)) {
    const parsed = Number(raw);
    if (Number.isSafeInteger(parsed) && parsed > 0) return parsed;
  }
  return DEFAULT_MCP_TOOL_OUTPUT_SPILL_BYTES;
}

const utf8Bytes = (text: string) => Buffer.byteLength(text, "utf8");

function countLines(text: string): number {
  if (text.length === 0) return 0;
  let lines = 1;
  for (let index = 0; index < text.length; index += 1) {
    if (text.charCodeAt(index) === 10) lines += 1;
  }
  return lines;
}

function safeSliceStart(text: string, count: number): string {
  if (count <= 0) return "";
  if (count >= text.length) return text;
  let end = count;
  const lastCode = text.charCodeAt(end - 1);
  if (lastCode >= 0xd800 && lastCode <= 0xdbff) {
    end -= 1;
  }
  return text.slice(0, end);
}

function safeSliceEnd(text: string, count: number): string {
  if (count <= 0) return "";
  if (count >= text.length) return text;
  let start = text.length - count;
  const firstCode = text.charCodeAt(start);
  if (firstCode >= 0xdc00 && firstCode <= 0xdfff) {
    start += 1;
  }
  return text.slice(start);
}

export function buildSpilledOutputPreview(
  payload: string,
  options?: {
    readonly headChars?: number;
    readonly tailChars?: number;
  },
): string {
  const headChars = Math.max(0, options?.headChars ?? DEFAULT_PREVIEW_HEAD_CHARS);
  const tailChars = Math.max(0, options?.tailChars ?? DEFAULT_PREVIEW_TAIL_CHARS);
  if (payload.length <= headChars + tailChars) return payload;
  const head = safeSliceStart(payload, headChars);
  const tail = safeSliceEnd(payload, tailChars);
  if (head.length + tail.length >= payload.length) return payload;
  const omittedChars = payload.length - head.length - tail.length;
  const omittedBytes = utf8Bytes(payload) - utf8Bytes(head) - utf8Bytes(tail);
  return `${head}\n\n... [${omittedBytes} bytes / ${omittedChars} chars omitted: read full output from the saved file] ...\n\n${tail}`;
}

function sanitizeToolFileSegment(toolName: string): string {
  const cleaned = toolName
    .replace(/[^a-zA-Z0-9_-]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 48)
    .replace(/-+$/g, "");
  return cleaned || "tool";
}

export const sweepExpiredSpillFiles = Effect.fn("McpToolOutputSpill.sweepExpiredSpillFiles")(
  function* (input: {
    readonly dir: string;
    readonly nowMs: number;
    readonly maxAgeMs?: number;
    readonly fileSystem: FileSystem.FileSystem;
    readonly path: Path.Path;
  }): Effect.fn.Return<number> {
    const maxAgeMs = input.maxAgeMs ?? SPILL_FILE_MAX_AGE_MS;
    const entries = yield* input.fileSystem
      .readDirectory(input.dir)
      .pipe(Effect.orElseSucceed(() => [] as ReadonlyArray<string>));
    let deleted = 0;
    for (const entry of entries) {
      const target = input.path.join(input.dir, entry);
      const stat = yield* input.fileSystem.stat(target).pipe(Effect.option);
      if (Option.isNone(stat) || stat.value.type !== "File") continue;
      const modified = Option.getOrNull(stat.value.mtime);
      if (modified !== null && input.nowMs - modified.getTime() > maxAgeMs) {
        const removed = yield* input.fileSystem.remove(target).pipe(
          Effect.as(true),
          Effect.orElseSucceed(() => false),
        );
        if (removed) deleted += 1;
      }
    }
    return deleted;
  },
);

export const spillTextToOutputFile = Effect.fn("McpToolOutputSpill.spillTextToOutputFile")(
  function* (input: {
    readonly toolName: string;
    readonly payload: string;
    readonly extension?: "json" | "txt";
    readonly services?: SpillServicesContext;
  }): Effect.fn.Return<Option.Option<SpilledOutputFile>> {
    return yield* Effect.gen(function* () {
      const serverConfig =
        input.services?.serverConfig ??
        Option.getOrUndefined(yield* Effect.serviceOption(ServerConfig.ServerConfig));
      const fileSystem =
        input.services?.fileSystem ??
        Option.getOrUndefined(yield* Effect.serviceOption(FileSystem.FileSystem));
      const path =
        input.services?.path ?? Option.getOrUndefined(yield* Effect.serviceOption(Path.Path));
      if (serverConfig === undefined || fileSystem === undefined || path === undefined) {
        return Option.none();
      }

      const secureRandom =
        input.services?.secureRandom ??
        Option.getOrUndefined(yield* Effect.serviceOption(SecureRandom.SecureRandom));
      const millis = yield* Clock.currentTimeMillis;
      const unique = (secureRandom ? yield* secureRandom.uuidV4() : nextSpillFallbackId()).slice(
        0,
        8,
      );
      const dir = path.join(serverConfig.stateDir, MCP_TOOL_OUTPUT_SPILL_DIRNAME);
      const extension = input.extension ?? "txt";
      const fileName = `${sanitizeToolFileSegment(input.toolName)}-${millis.toString(36)}-${unique}.${extension}`;
      const filePath = path.join(dir, fileName);

      yield* fileSystem.makeDirectory(dir, { recursive: true });
      yield* fileSystem.chmod(dir, 0o700).pipe(Effect.ignore);
      yield* fileSystem.writeFileString(filePath, input.payload);

      const lastSweep = lastSweepAtByDir.get(dir);
      if (
        lastSweep === undefined ||
        millis < lastSweep ||
        millis - lastSweep >= SPILL_SWEEP_INTERVAL_MS
      ) {
        lastSweepAtByDir.set(dir, millis);
        yield* sweepExpiredSpillFiles({
          dir,
          nowMs: millis,
          fileSystem,
          path,
        }).pipe(Effect.ignoreCause);
      }

      return Option.some({
        path: filePath,
        bytes: utf8Bytes(input.payload),
        lines: countLines(input.payload),
      });
    }).pipe(
      Effect.catchCause((cause) =>
        Effect.logWarning("Could not spill oversized MCP tool output to file.", {
          toolName: input.toolName,
          cause,
        }).pipe(Effect.as(Option.none())),
      ),
    );
  },
);

function encodeJsonSafe(value: unknown, spacing?: number): string | undefined {
  try {
    return JSON.stringify(value, null, spacing);
  } catch {
    return undefined;
  }
}

export const spillOversizedCallToolResult = Effect.fn(
  "McpToolOutputSpill.spillOversizedCallToolResult",
)(function* (
  toolName: string,
  result: McpSchema.CallToolResult,
  options?: {
    readonly maxBytes?: number;
    readonly services?: SpillServicesContext;
  },
): Effect.fn.Return<McpSchema.CallToolResult> {
  const limitBytes = options?.maxBytes ?? resolveMcpToolOutputSpillBytes();
  if (limitBytes <= 0) return result;

  const hasStructured = result.structuredContent !== undefined;
  const compactStructured = hasStructured ? encodeJsonSafe(result.structuredContent) : undefined;
  if (hasStructured && compactStructured === undefined) return result;

  const contentParts = result.content ?? [];
  const extraTextParts: Array<string> = [];
  const nonTextParts: Array<(typeof contentParts)[number]> = [];
  let extraTextBytes = 0;

  for (const part of contentParts) {
    if (part.type === "text") {
      if (hasStructured && part.text === compactStructured) continue;
      extraTextParts.push(part.text);
      extraTextBytes += utf8Bytes(part.text);
    } else {
      nonTextParts.push(part);
    }
  }

  const totalTextBytes =
    (compactStructured === undefined ? 0 : utf8Bytes(compactStructured)) + extraTextBytes;
  if (totalTextBytes <= limitBytes) return result;

  let rawPayload: string | undefined;
  let extension: "json" | "txt";
  if (hasStructured && extraTextParts.length === 0) {
    rawPayload = encodeJsonSafe(result.structuredContent, 2) ?? compactStructured;
    extension = "json";
  } else if (hasStructured) {
    rawPayload = encodeJsonSafe(
      {
        structuredContent: result.structuredContent,
        contentText: extraTextParts,
      },
      2,
    );
    extension = "json";
  } else {
    rawPayload = extraTextParts.join("\n\n");
    extension = "txt";
  }

  if (rawPayload === undefined) return result;

  const saved = yield* spillTextToOutputFile({
    toolName,
    payload: rawPayload,
    extension,
    ...(options?.services === undefined ? {} : { services: options.services }),
  });
  if (Option.isNone(saved)) return result;

  const summary = {
    spilledToFile: true,
    tool: toolName,
    outputPath: saved.value.path,
    totalBytes: saved.value.bytes,
    totalLines: saved.value.lines,
    preview: buildSpilledOutputPreview(rawPayload),
    hint: `Output exceeded ${limitBytes} bytes and was saved in full to ${saved.value.path}. Read specific line ranges or search this file instead of relying on the preview.`,
  };

  return new McpSchema.CallToolResult({
    ...(result.isError === undefined ? {} : { isError: result.isError }),
    structuredContent: summary,
    content: [{ type: "text", text: encodeJsonSafe(summary) ?? "" }, ...nonTextParts],
  });
});
