// @effect-diagnostics-next-line nodeBuiltinImport:off - Effect's symlink has no type argument, and Windows needs a junction to link without elevation.
import * as NodeFSP from "node:fs/promises";

import type {
  AntigravitySettings,
  ServerProviderUsageLimits,
  ServerProviderUsageWindow,
} from "@t3tools/contracts";
import { writeFileStringAtomically } from "@t3tools/shared/atomicWrite";
import * as HostProcess from "@t3tools/shared/HostProcess";
import * as Clock from "effect/Clock";
import * as Digest from "effect/crypto/Digest";
import * as DateTime from "effect/DateTime";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Option from "effect/Option";
import * as Path from "effect/Path";
import * as Schema from "effect/Schema";
import * as Scope from "effect/Scope";
import * as Semaphore from "effect/Semaphore";
import * as ChildProcess from "effect/process/ChildProcess";
import * as ChildProcessSpawner from "effect/process/ChildProcessSpawner";

import { collectUint8StreamText } from "@t3tools/provider-core/server/collectStreamText";
import {
  makeUnavailableUsageLimits,
  makeUsageLimits,
} from "@t3tools/provider-core/server/usageLimits";
import type {
  AntigravityExecutable,
  AntigravityInstallationError,
} from "./AntigravityInstallation.ts";

class UsageProbeLinkError extends Schema.TaggedError<UsageProbeLinkError>()(
  "UsageProbeLinkError",
  { cause: Schema.Defect() },
) {}

const DEFAULT_CACHE_TTL_MS = 5 * 60_000;
// Anson 版：每個帳號一支 `agy -p /usage`；1～4 號同時刷新時排隊，一次只跑一支，免得冷啟動瞬間搶 CPU。
const CLI_USAGE_PERMITS = Semaphore.makeUnsafe(1);
const CLI_USAGE_TIMEOUT = "25 seconds";
const MAX_CLI_USAGE_STDOUT_BYTES = 512 * 1024;
const MAX_CLI_USAGE_STDERR_BYTES = 32 * 1024;

const SUMMARY_WINDOW_MINS = new Map([
  ["5h", 5 * 60],
  ["weekly", 7 * 24 * 60],
]);

const STRIPPED_USAGE_ENV_KEYS = new Set([
  "GEMINI_API_KEY",
  "GOOGLE_API_KEY",
  "GOOGLE_APPLICATION_CREDENTIALS",
  "GOOGLE_CLOUD_PROJECT",
  "GOOGLE_CLOUD_LOCATION",
  "GOOGLE_CLOUD_QUOTA_PROJECT",
  "GOOGLE_GENAI_USE_VERTEXAI",
  "GCLOUD_PROJECT",
  "CLOUDSDK_CORE_PROJECT",
  "AGY_ACP_CCPA_PROJECT",
  "AGY_ACP_ENABLE_OAUTH",
  "GEMINI_HOME",
  "AGY_ACP_FORCE_FILE_STORAGE",
  "AGY_CLI_FORCE_FILE_TOKEN_STORAGE",
  "AGY_CLI_DISABLE_AUTO_UPDATE",
  "BROWSER",
  "SSH_CONNECTION",
  "SSH_CLIENT",
  "SSH_TTY",
  "ELECTRON_RUN_AS_NODE",
  "CHROME_CRASHPAD_PIPE_NAME",
]);

const CliBucket = Schema.Struct({
  id: Schema.NonEmptyString,
  name: Schema.optional(Schema.String),
  description: Schema.optional(Schema.String),
  window: Schema.optional(Schema.String),
  remaining_fraction: Schema.optional(Schema.Number),
  reset_time: Schema.optional(Schema.String),
});

const CliGroup = Schema.Struct({
  name: Schema.optional(Schema.String),
  buckets: Schema.optional(Schema.Array(CliBucket)),
});

const CliUsageOutput = Schema.Struct({
  status: Schema.optional(Schema.String),
  command: Schema.optional(
    Schema.Struct({
      name: Schema.optional(Schema.String),
      data: Schema.optional(
        Schema.Struct({
          groups: Schema.optional(Schema.Array(CliGroup)),
        }),
      ),
    }),
  ),
});

const TokenMetadata = Schema.Struct({
  id_token_email: Schema.optional(Schema.String),
});

const decodeCliUsageOutput = Schema.decodeUnknownEffect(Schema.fromJsonString(CliUsageOutput));
const decodeTokenMetadata = Schema.decodeUnknownEffect(Schema.fromJsonString(TokenMetadata));

const sha256 = Effect.fnUntraced(function* (text: string) {
  const digest = yield* (yield* Digest.Digest).digest(
    Digest.sha256,
    new TextEncoder().encode(text),
  );
  return Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
});

function iso(value: string | undefined): string | undefined {
  const parsed = value ? DateTime.make(value) : Option.none();
  return Option.isSome(parsed) ? DateTime.formatIso(parsed.value) : undefined;
}

function resolveCliResetTime(
  bucket: typeof CliBucket.Type,
  windowDurationMins: number | undefined,
  requestedAt: number,
): string | undefined {
  if (!bucket.reset_time) return undefined;
  const parsedMs = Date.parse(bucket.reset_time);
  if (!Number.isFinite(parsedMs) || parsedMs <= 0) return undefined;
  const untouched =
    bucket.remaining_fraction === 1 &&
    (bucket.description === undefined || bucket.description === "") &&
    windowDurationMins !== undefined &&
    Math.abs(parsedMs - requestedAt - windowDurationMins * 60_000) <= 60_000;
  return untouched ? undefined : iso(bucket.reset_time);
}

function familyLabel(bucketId: string, groupName: string | undefined): string {
  if (bucketId.startsWith("gemini-argon-")) return groupName?.trim() || "Gemini Argon";
  if (bucketId.startsWith("gemini-carbon-")) return groupName?.trim() || "Gemini Carbon";
  if (bucketId.startsWith("gemini-")) return "Gemini";
  if (bucketId.startsWith("3p-")) return "Claude & GPT (shared)";
  return groupName?.trim() || bucketId;
}

/** Parses `agy -p /usage --output-format json` stdout into quota windows. */
export const parseAntigravityCliUsageOutput = (rawJson: string, requestedAt: number) =>
  decodeCliUsageOutput(rawJson).pipe(
    Effect.map((parsed) => {
      const windows = new Map<string, ServerProviderUsageWindow>();
      if (parsed.status !== undefined && parsed.status !== "SUCCESS") return [];
      for (const group of parsed.command?.data?.groups ?? []) {
        for (const bucket of group.buckets ?? []) {
          if (
            bucket.remaining_fraction === undefined ||
            !Number.isFinite(bucket.remaining_fraction)
          ) {
            continue;
          }
          const weekly = bucket.window === "weekly" || bucket.id.endsWith("-weekly");
          const session = bucket.window === "5h" || bucket.id.endsWith("-5h");
          const windowDurationMins = SUMMARY_WINDOW_MINS.get(
            bucket.window ?? (weekly ? "weekly" : session ? "5h" : ""),
          );
          const resetsAt = resolveCliResetTime(bucket, windowDurationMins, requestedAt);
          const family = familyLabel(bucket.id, group.name);
          const suffix = weekly ? "Weekly" : session ? "5-hour" : bucket.name?.trim() || "Quota";
          const window: ServerProviderUsageWindow = {
            id: bucket.id,
            label: `${family} · ${suffix}`,
            kind: weekly ? "weekly" : session ? "session" : "other",
            usedPercent: (1 - Math.max(0, Math.min(1, bucket.remaining_fraction))) * 100,
            ...(resetsAt ? { resetsAt } : {}),
            ...(windowDurationMins === undefined ? {} : { windowDurationMins }),
          };
          windows.set(window.id, window);
        }
      }
      return [...windows.values()];
    }),
  );

function buildCliUsageEnvironment(input: {
  readonly baseEnv: NodeJS.ProcessEnv;
  readonly tempHome: string;
  readonly userHome: string;
  readonly profileDirectory: string;
  readonly platform: NodeJS.Platform;
}): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {};
  for (const [key, value] of Object.entries(input.baseEnv)) {
    if (!STRIPPED_USAGE_ENV_KEYS.has(key.toUpperCase())) {
      env[key] = value;
    }
  }
  return {
    ...env,
    HOME: input.tempHome,
    T3_AGY_REAL_HOME: input.userHome,
    GEMINI_HOME: input.profileDirectory,
    AGY_CLI_FORCE_FILE_TOKEN_STORAGE: "1",
    AGY_CLI_DISABLE_AUTO_UPDATE: "true",
    BROWSER: input.platform === "win32" ? "cmd /c exit 1" : "/usr/bin/false",
  };
}

export const makeAntigravityUsageProbe = Effect.fn("makeAntigravityUsageProbe")(function* (input: {
  readonly profileDirectory: string;
  readonly authMethod: AntigravitySettings["authMethod"];
  readonly userHome: string;
  readonly baseEnv: NodeJS.ProcessEnv;
  readonly resolveExecutable: Effect.Effect<
    AntigravityExecutable,
    AntigravityInstallationError,
    Scope.Scope
  >;
  readonly cacheTtlMs?: number;
}) {
  const fs = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  const spawner = yield* ChildProcessSpawner.ChildProcessSpawner;
  const crypto = yield* Digest.Digest;
  const platform = yield* HostProcess.Platform;
  const cacheTtlMs = input.cacheTtlMs ?? DEFAULT_CACHE_TTL_MS;

  const profileDirectory = path.resolve(input.profileDirectory);
  const cliTokenPath = path.join(profileDirectory, "antigravity-cli", "antigravity-oauth-token");
  const acpCliTokenPath = path.join(profileDirectory, "antigravity-acp", "antigravity-oauth-token");
  const acpLegacyTokenPath = path.join(profileDirectory, "antigravity-acp", "acp_token.json");

  let cached:
    | {
        readonly fingerprint: string | undefined;
        readonly cachedAt: number;
        readonly limits: ServerProviderUsageLimits;
      }
    | undefined;
  let generation = 0;

  const readLocalCredentialState = Effect.gen(function* () {
    const [hasCli, hasAcpCli, hasLegacy] = yield* Effect.all(
      [fs.exists(cliTokenPath), fs.exists(acpCliTokenPath), fs.exists(acpLegacyTokenPath)],
      { concurrency: "unbounded" },
    );
    if (!hasCli && hasAcpCli) {
      const contents = yield* fs
        .readFileString(acpCliTokenPath)
        .pipe(Effect.orElseSucceed(() => undefined));
      if (contents !== undefined) {
        yield* writeFileStringAtomically({ filePath: cliTokenPath, contents }).pipe(
          Effect.andThen(fs.chmod(cliTokenPath, 0o600)),
          Effect.provideService(FileSystem.FileSystem, fs),
          Effect.provideService(Path.Path, path),
          Effect.ignore,
        );
      }
    }
    const tokenText = hasCli
      ? yield* fs.readFileString(cliTokenPath).pipe(Effect.orElseSucceed(() => undefined))
      : hasAcpCli
        ? yield* fs.readFileString(acpCliTokenPath).pipe(Effect.orElseSucceed(() => undefined))
        : undefined;
    const email = tokenText
      ? yield* decodeTokenMetadata(tokenText).pipe(
          Effect.map((meta) => meta.id_token_email?.trim().toLowerCase() || undefined),
          Effect.orElseSucceed(() => undefined),
        )
      : undefined;
    const fingerprint = email
      ? yield* sha256(`google-email\0${email}`).pipe(Effect.provideService(Digest.Digest, crypto))
      : undefined;
    return {
      hasCredential: hasCli || hasAcpCli || hasLegacy,
      fingerprint,
    };
  });

  const runCliUsage = Effect.fn("AntigravityUsageProbe.runCliUsage")(function* (
    fingerprint: string | undefined,
  ) {
    const checkedAt = DateTime.formatIso(yield* DateTime.now);
    const requestedAt = yield* Clock.currentTimeMillis;
    return yield* Effect.scoped(
      Effect.gen(function* () {
        const executable = yield* input.resolveExecutable;
        const tempHome = yield* fs.makeTempDirectoryScoped({ prefix: "t3-ag-usage-" });
        const geminiLink = path.join(tempHome, ".gemini");
        yield* Effect.tryPromise({
          try: () =>
            NodeFSP.symlink(
              profileDirectory,
              geminiLink,
              platform === "win32" ? "junction" : "dir",
            ),
          catch: (cause) => new UsageProbeLinkError({ cause }),
        });
        const env = buildCliUsageEnvironment({
          baseEnv: input.baseEnv,
          tempHome,
          userHome: input.userHome,
          profileDirectory,
          platform,
        });
        const child = yield* spawner.spawn(
          ChildProcess.make(
            executable.executablePath,
            ["-p", "/usage", "--output-format", "json"],
            {
              cwd: tempHome,
              env,
              extendEnv: false,
              shell: false,
              stdin: "ignore",
              stdout: "pipe",
              stderr: "pipe",
            },
          ),
        );
        const [stdout, _stderr, exitCode] = yield* Effect.all(
          [
            collectUint8StreamText({
              stream: child.stdout,
              maxBytes: MAX_CLI_USAGE_STDOUT_BYTES,
            }),
            collectUint8StreamText({
              stream: child.stderr,
              maxBytes: MAX_CLI_USAGE_STDERR_BYTES,
            }),
            child.exitCode,
          ],
          { concurrency: "unbounded" },
        );
        if (Number(exitCode) !== 0 || stdout.truncated) {
          return makeUnavailableUsageLimits({
            checkedAt,
            reason: "probeFailed",
            message: "Could not read Antigravity limits. Refresh provider status to retry.",
          });
        }
        const windows = yield* parseAntigravityCliUsageOutput(stdout.text, requestedAt);
        if (windows.length === 0) {
          return makeUnavailableUsageLimits({
            checkedAt,
            reason: "probeFailed",
            message: "Antigravity did not return usable quota information.",
          });
        }
        return {
          ...makeUsageLimits({ checkedAt, windows }),
          ...(fingerprint ? { credentialFingerprint: fingerprint } : {}),
        };
      }),
    );
  });

  const probe = Effect.fn("AntigravityUsageProbe.probe")(function* (options?: {
    readonly force?: boolean;
  }) {
    const startedGeneration = generation;
    const checkedAt = DateTime.formatIso(yield* DateTime.now);
    if (input.authMethod !== "oauth-personal" && input.authMethod !== "oauth-business") {
      return makeUnavailableUsageLimits({ checkedAt, reason: "unsupported" });
    }
    // Unreadable token files should not fail the probe; try the CLI and let it decide.
    const { hasCredential, fingerprint } = yield* readLocalCredentialState.pipe(
      Effect.orElseSucceed(() => ({ hasCredential: true, fingerprint: undefined })),
    );
    if (!hasCredential && input.authMethod === "oauth-personal") {
      cached = undefined;
      return makeUnavailableUsageLimits({
        checkedAt,
        reason: "unsupported",
        message: "Sign in with Google to see Antigravity limits.",
      });
    }
    const now = yield* Clock.currentTimeMillis;
    if (
      options?.force !== true &&
      cached !== undefined &&
      cached.fingerprint === fingerprint &&
      now - cached.cachedAt < cacheTtlMs
    ) {
      return cached.limits;
    }
    const result = yield* runCliUsage(fingerprint).pipe(
      Effect.timeout(CLI_USAGE_TIMEOUT),
      CLI_USAGE_PERMITS.withPermit,
      Effect.catch(() =>
        Effect.gen(function* () {
          return makeUnavailableUsageLimits({
            checkedAt: DateTime.formatIso(yield* DateTime.now),
            reason: "probeFailed",
            message: "Could not read Antigravity limits. Refresh provider status to retry.",
          });
        }),
      ),
    );
    if (!result.unavailable && generation === startedGeneration) {
      cached = {
        fingerprint,
        cachedAt: yield* Clock.currentTimeMillis,
        limits: result,
      };
    }
    return result;
  });

  return {
    probe,
    clear: Effect.sync(() => {
      cached = undefined;
      generation++;
    }),
  };
});
