import {
  ProviderDriverKind,
  ProviderInstanceId,
  type ServerProvider,
  type ServerProviderUsageWindow,
} from "@t3tools/contracts";
import { describe, expect, it } from "vite-plus/test";

import { findUsageLimitSwitchTarget, providerQuotaSignal } from "./providerQuota.logic";

const NOW = Date.parse("2026-12-01T12:00:00.000Z");
const MODEL = "claude-sonnet-4-6";

function window(id: string, usedPercent: number, resetsAt?: string): ServerProviderUsageWindow {
  return { id, kind: "weekly", label: id, usedPercent, ...(resetsAt ? { resetsAt } : {}) };
}

function antigravity(
  instanceId: string,
  windows: ServerProviderUsageWindow[] | null,
  overrides: Partial<ServerProvider> = {},
): ServerProvider {
  return {
    instanceId: ProviderInstanceId.make(instanceId),
    driver: ProviderDriverKind.make("antigravity"),
    displayName: instanceId.replace("antigravity", "Antigravity "),
    enabled: true,
    installed: true,
    version: null,
    status: "ready",
    auth: { status: "authenticated" },
    checkedAt: "2026-12-01T11:59:00.000Z",
    models: [
      {
        slug: MODEL,
        name: "Claude Sonnet",
        isCustom: false,
        capabilities: null,
      },
    ],
    slashCommands: [],
    skills: [],
    ...(windows === null
      ? {}
      : { usageLimits: { checkedAt: "2026-12-01T11:59:00.000Z", windows } }),
    ...overrides,
  } as ServerProvider;
}

describe("providerQuotaSignal", () => {
  it("shows nothing without usage windows", () => {
    expect(providerQuotaSignal(antigravity("antigravity1", null), NOW)).toBeNull();
    expect(providerQuotaSignal(antigravity("antigravity1", []), NOW)).toBeNull();
  });

  it("is green with plenty left, orange under 20% and red when used up", () => {
    expect(providerQuotaSignal(antigravity("a", [window("claude-pool", 40)]), NOW)?.level).toBe(
      "ok",
    );
    const low = providerQuotaSignal(
      antigravity("a", [window("gemini-pool", 10), window("claude-pool", 85)]),
      NOW,
    );
    expect(low).toMatchObject({ level: "low", remainingPercent: 15 });
    expect(providerQuotaSignal(antigravity("a", [window("claude-pool", 100)]), NOW)?.level).toBe(
      "out",
    );
  });

  it("is red when the provider is unavailable", () => {
    expect(
      providerQuotaSignal(antigravity("a", [window("claude-pool", 0)], { status: "error" }), NOW)
        ?.level,
    ).toBe("out");
  });

  it("treats a window whose reset has passed as full", () => {
    expect(
      providerQuotaSignal(
        antigravity("a", [window("claude-pool", 100, "2026-12-01T11:00:00.000Z")]),
        NOW,
      ),
    ).toMatchObject({ level: "ok", remainingPercent: 100 });
  });
});

describe("findUsageLimitSwitchTarget", () => {
  const failedSelection = { instanceId: ProviderInstanceId.make("antigravity1"), model: MODEL };

  it("picks another enabled Antigravity account with the most quota left", () => {
    const target = findUsageLimitSwitchTarget({
      failedSelection,
      now: NOW,
      providers: [
        antigravity("antigravity1", [window("claude-pool", 100)]),
        antigravity("antigravity2", [window("claude-pool", 70)]),
        antigravity("antigravity3", [window("claude-pool", 20)]),
        antigravity("antigravity4", null),
      ],
    });
    expect(target).toEqual({
      instanceId: ProviderInstanceId.make("antigravity3"),
      model: MODEL,
      displayName: "Antigravity 3",
    });
  });

  it("skips accounts that are out for this model, disabled, signed out or lack the model", () => {
    const target = findUsageLimitSwitchTarget({
      failedSelection,
      now: NOW,
      providers: [
        antigravity("antigravity1", [window("claude-pool", 100)]),
        antigravity("antigravity2", [window("claude-pool", 100)]),
        antigravity("antigravity3", null, { enabled: false }),
        antigravity("antigravity4", null, { auth: { status: "unauthenticated" } }),
        antigravity("antigravity5", null, { models: [] }),
      ],
    });
    expect(target).toBeNull();
  });

  it("keeps an account whose other model family is out", () => {
    const target = findUsageLimitSwitchTarget({
      failedSelection,
      now: NOW,
      providers: [
        antigravity("antigravity1", [window("claude-pool", 100)]),
        antigravity("antigravity2", [window("gemini-pool", 100), window("claude-pool", 30)]),
      ],
    });
    expect(target?.instanceId).toBe(ProviderInstanceId.make("antigravity2"));
  });

  it("ranks candidates by the failing model's pool rather than an unrelated family's pool", () => {
    const target = findUsageLimitSwitchTarget({
      failedSelection,
      now: NOW,
      providers: [
        antigravity("antigravity1", [window("3p-weekly", 100)]),
        antigravity("antigravity2", [window("gemini-weekly", 100), window("3p-weekly", 10)]),
        antigravity("antigravity3", [window("gemini-weekly", 50), window("3p-weekly", 80)]),
      ],
    });
    expect(target?.instanceId).toBe(ProviderInstanceId.make("antigravity2"));
  });

  it("honours a project that turns an account off", () => {
    const target = findUsageLimitSwitchTarget({
      failedSelection,
      now: NOW,
      providers: [antigravity("antigravity1", null), antigravity("antigravity2", null)],
      isInstanceEnabled: (instanceId) => instanceId !== "antigravity2",
    });
    expect(target).toBeNull();
  });

  it("offers nothing for other providers", () => {
    const target = findUsageLimitSwitchTarget({
      failedSelection: { instanceId: ProviderInstanceId.make("claudeAgent"), model: MODEL },
      now: NOW,
      providers: [
        antigravity("claudeAgent", null, { driver: ProviderDriverKind.make("claudeAgent") }),
        antigravity("antigravity2", null),
      ],
    });
    expect(target).toBeNull();
  });
});
