import * as NodeCrypto from "@effect/platform-node/NodeCrypto";
import * as NodeServices from "@effect/platform-node/NodeServices";
import { describe, expect, it } from "@effect/vitest";
import * as HostProcess from "@t3tools/shared/HostProcess";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Layer from "effect/Layer";
import * as Path from "effect/Path";
import * as Sink from "effect/Sink";
import * as Stream from "effect/Stream";
import * as ChildProcessSpawner from "effect/process/ChildProcessSpawner";

import {
  makeAntigravityUsageProbe,
  parseAntigravityCliUsageOutput,
} from "./antigravityUsageLimits.ts";

const BaseLayer = Layer.mergeAll(
  NodeServices.layer,
  NodeCrypto.layer,
  Layer.succeed(HostProcess.Platform, "darwin"),
);

const SAMPLE_CLI_OUTPUT = JSON.stringify({
  conversation_id: "",
  status: "SUCCESS",
  duration_seconds: 0,
  num_turns: 0,
  command: {
    name: "usage",
    data: {
      groups: [
        {
          name: "Gemini Models",
          buckets: [
            {
              id: "gemini-weekly",
              name: "Weekly Limit Remaining",
              description: "You have used some of your weekly limit.",
              window: "weekly",
              remaining_fraction: 0.87,
              reset_time: "2026-12-03T07:35:22Z",
            },
            {
              id: "gemini-5h",
              name: "Five Hour Limit Remaining",
              description: "You have used some of your 5-hour limit.",
              window: "5h",
              remaining_fraction: 0.97,
              reset_time: "2026-11-28T04:14:16Z",
            },
          ],
        },
        {
          name: "Claude and GPT models",
          buckets: [
            {
              id: "3p-weekly",
              name: "Weekly Limit Remaining",
              window: "weekly",
              remaining_fraction: 1,
              reset_time: "1970-01-01T00:00:00Z",
            },
            {
              id: "3p-5h",
              name: "Five Hour Limit Remaining",
              window: "5h",
              remaining_fraction: 1,
              reset_time: "1970-01-01T00:00:00Z",
            },
          ],
        },
      ],
    },
  },
});

describe("parseAntigravityCliUsageOutput", () => {
  it.effect("parses CLI /usage JSON groups and drops epoch reset placeholders", () =>
    Effect.gen(function* () {
      const requestedAt = Date.parse("2026-11-28T01:30:00Z");
      const windows = yield* parseAntigravityCliUsageOutput(SAMPLE_CLI_OUTPUT, requestedAt);
      expect(windows).toEqual([
        {
          id: "gemini-weekly",
          label: "Gemini · Weekly",
          kind: "weekly",
          usedPercent: expect.closeTo(13, 5),
          resetsAt: "2026-12-03T07:35:22.000Z",
          windowDurationMins: 7 * 24 * 60,
        },
        {
          id: "gemini-5h",
          label: "Gemini · 5-hour",
          kind: "session",
          usedPercent: expect.closeTo(3, 5),
          resetsAt: "2026-11-28T04:14:16.000Z",
          windowDurationMins: 5 * 60,
        },
        {
          id: "3p-weekly",
          label: "Claude & GPT (shared) · Weekly",
          kind: "weekly",
          usedPercent: 0,
          windowDurationMins: 7 * 24 * 60,
        },
        {
          id: "3p-5h",
          label: "Claude & GPT (shared) · 5-hour",
          kind: "session",
          usedPercent: 0,
          windowDurationMins: 5 * 60,
        },
      ]);
    }),
  );

  it.effect("omits untouched rolling full-window reset timestamps", () =>
    Effect.gen(function* () {
      const requestedAt = Date.parse("2026-11-28T01:30:00Z");
      const raw = JSON.stringify({
        status: "SUCCESS",
        command: {
          name: "usage",
          data: {
            groups: [
              {
                name: "Gemini Models",
                buckets: [
                  {
                    id: "gemini-5h",
                    window: "5h",
                    remaining_fraction: 1,
                    reset_time: "2026-11-28T06:30:00Z",
                  },
                ],
              },
            ],
          },
        },
      });
      const windows = yield* parseAntigravityCliUsageOutput(raw, requestedAt);
      expect(windows).toEqual([
        {
          id: "gemini-5h",
          label: "Gemini · 5-hour",
          kind: "session",
          usedPercent: 0,
          windowDurationMins: 5 * 60,
        },
      ]);
    }),
  );
});

describe("makeAntigravityUsageProbe", () => {
  it.effect("returns unsupported without spawning when not signed in or using API key", () =>
    Effect.gen(function* () {
      const fs = yield* FileSystem.FileSystem;
      const profileDirectory = yield* fs.makeTempDirectoryScoped({ prefix: "t3-ag-usage-test-" });
      let spawnCount = 0;
      const spawner = ChildProcessSpawner.make(() =>
        Effect.sync(() => {
          spawnCount += 1;
          return {} as never;
        }),
      );

      const noCreds = yield* makeAntigravityUsageProbe({
        profileDirectory,
        authMethod: "oauth-personal",
        userHome: "/tmp/user-home",
        baseEnv: {},
        resolveExecutable: Effect.succeed({
          executablePath: "/usr/local/bin/agy",
          source: "path",
          version: "1.5.18",
          managedVersionDirectory: null,
        }),
      }).pipe(Effect.provideService(ChildProcessSpawner.ChildProcessSpawner, spawner));

      const missingResult = yield* noCreds.probe();
      expect(missingResult.unavailable?.reason).toBe("unsupported");

      const apiKeyProbe = yield* makeAntigravityUsageProbe({
        profileDirectory,
        authMethod: "gemini-api-key",
        userHome: "/tmp/user-home",
        baseEnv: {},
        resolveExecutable: Effect.succeed({
          executablePath: "/usr/local/bin/agy",
          source: "path",
          version: "1.5.18",
          managedVersionDirectory: null,
        }),
      }).pipe(Effect.provideService(ChildProcessSpawner.ChildProcessSpawner, spawner));

      const apiKeyResult = yield* apiKeyProbe.probe();
      expect(apiKeyResult.unavailable?.reason).toBe("unsupported");
      expect(spawnCount).toBe(0);
    }).pipe(Effect.provide(BaseLayer)),
  );

  it.effect(
    "spawns official CLI with isolated HOME/.gemini, caches within TTL, and refreshes on force",
    () =>
      Effect.gen(function* () {
        const fs = yield* FileSystem.FileSystem;
        const path = yield* Path.Path;
        const profileDirectory = yield* fs.makeTempDirectoryScoped({
          prefix: "t3-ag-usage-test-",
        });
        const acpDir = path.join(profileDirectory, "antigravity-acp");
        yield* fs.makeDirectory(acpDir, { recursive: true });
        yield* fs.writeFileString(
          path.join(acpDir, "antigravity-oauth-token"),
          JSON.stringify({
            id_token_email: "User@Example.com",
            token: { access_token: "a", refresh_token: "r" },
          }),
        );

        const spawnedCalls: Array<{
          readonly command: string;
          readonly args: ReadonlyArray<string>;
          readonly env: Record<string, string | undefined>;
          readonly geminiTarget: string;
        }> = [];

        const spawner = ChildProcessSpawner.make((command) =>
          Effect.gen(function* () {
            const standard = command as unknown as {
              readonly command: string;
              readonly args: ReadonlyArray<string>;
              readonly options: { readonly env?: Record<string, string | undefined> };
            };
            const env = standard.options.env ?? {};
            const geminiTarget = yield* fs
              .readLink(path.join(env.HOME ?? "", ".gemini"))
              .pipe(Effect.orElseSucceed(() => ""));
            spawnedCalls.push({
              command: standard.command,
              args: standard.args,
              env,
              geminiTarget,
            });
            return ChildProcessSpawner.makeHandle({
              pid: ChildProcessSpawner.ProcessId(1234),
              stdin: {} as never,
              stdout: Stream.make(new TextEncoder().encode(SAMPLE_CLI_OUTPUT)),
              stderr: Stream.empty,
              exitCode: Effect.succeed(ChildProcessSpawner.ExitCode(0)),
              isRunning: Effect.succeed(false),
              kill: () => Effect.void,
              unref: Effect.succeed(Effect.void),
              all: Stream.empty,
              getInputFd: () => Sink.drain,
              getOutputFd: () => Stream.empty,
            });
          }),
        );

        const usage = yield* makeAntigravityUsageProbe({
          profileDirectory,
          authMethod: "oauth-personal",
          userHome: "/Users/tester",
          baseEnv: { PATH: "/usr/bin", GEMINI_API_KEY: "should-be-stripped" },
          resolveExecutable: Effect.succeed({
            executablePath: "/Users/tester/.t3-agy-slots/1/agy",
            source: "override",
            version: "1.5.18",
            managedVersionDirectory: null,
          }),
          cacheTtlMs: 300_000,
        }).pipe(Effect.provideService(ChildProcessSpawner.ChildProcessSpawner, spawner));

        const first = yield* usage.probe();
        expect(first.unavailable).toBeUndefined();
        expect(first.windows.map((w) => w.id)).toEqual([
          "3p-5h",
          "gemini-5h",
          "3p-weekly",
          "gemini-weekly",
        ]);
        expect(first.credentialFingerprint).toBeTruthy();

        // Ensures acp token was mirrored to antigravity-cli for CLI print mode.
        expect(
          yield* fs.exists(
            path.join(profileDirectory, "antigravity-cli", "antigravity-oauth-token"),
          ),
        ).toBe(true);

        // Cached second call does not spawn again.
        const second = yield* usage.probe();
        expect(second.checkedAt).toBe(first.checkedAt);
        expect(spawnedCalls).toHaveLength(1);

        // Forced call bypasses TTL cache.
        yield* usage.probe({ force: true });
        expect(spawnedCalls).toHaveLength(2);

        const firstSpawn = spawnedCalls[0]!;
        expect(firstSpawn.command).toBe("/Users/tester/.t3-agy-slots/1/agy");
        expect(firstSpawn.args).toEqual(["-p", "/usage", "--output-format", "json"]);
        expect(firstSpawn.env.T3_AGY_REAL_HOME).toBe("/Users/tester");
        expect(firstSpawn.env.GEMINI_HOME).toBe(path.resolve(profileDirectory));
        expect(firstSpawn.env.AGY_CLI_FORCE_FILE_TOKEN_STORAGE).toBe("1");
        expect(firstSpawn.env.GEMINI_API_KEY).toBeUndefined();
        expect(firstSpawn.geminiTarget).toBe(path.resolve(profileDirectory));
      }).pipe(Effect.provide(BaseLayer)),
  );
});
