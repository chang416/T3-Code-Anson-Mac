import {
  isProviderAvailable,
  type ModelSelection,
  type ProviderInstanceId,
  type ServerProvider,
  type ServerProviderUsageWindow,
} from "@t3tools/contracts";
import { resolveProviderInstanceDisplayName } from "@t3tools/client-runtime/state/provider-instance-display";
import { exhaustedUsageWindow, remainingPercent } from "@t3tools/shared/usageLimits";

/** How much of an instance's quota is left: plenty, under the low mark, or none. */
export type ProviderQuotaLevel = "ok" | "low" | "out";

export interface ProviderQuotaSignal {
  readonly level: ProviderQuotaLevel;
  /** The least remaining across the instance's windows, 0–100. */
  readonly remainingPercent: number;
  readonly windows: ReadonlyArray<{ readonly label: string; readonly remainingPercent: number }>;
}

/** Below this share left, the dot turns from green to orange. */
export const LOW_QUOTA_PERCENT = 20;

function windowRemaining(window: ServerProviderUsageWindow, now: number): number {
  // A window whose reset has passed is full again even before the next probe says so.
  const resetsAt = window.resetsAt === undefined ? Number.NaN : Date.parse(window.resetsAt);
  return Number.isFinite(resetsAt) && resetsAt <= now ? 100 : remainingPercent(window);
}

/**
 * The quota light for one provider instance, from the usage windows its snapshot carries. No
 * windows means nothing is known, so no light is shown.
 */
export function providerQuotaSignal(
  provider: Pick<ServerProvider, "usageLimits" | "status">,
  now: number,
): ProviderQuotaSignal | null {
  const windows = provider.usageLimits?.windows ?? [];
  if (windows.length === 0) return null;
  const shown = windows.map((window) => ({
    label: window.label,
    remainingPercent: windowRemaining(window, now),
  }));
  const least = Math.min(...shown.map((window) => window.remainingPercent));
  const level: ProviderQuotaLevel =
    provider.status === "error" || least <= 0 ? "out" : least < LOW_QUOTA_PERCENT ? "low" : "ok";
  return { level, remainingPercent: least, windows: shown };
}

export interface UsageLimitSwitchTarget {
  readonly instanceId: ProviderInstanceId;
  readonly model: string;
  readonly displayName: string;
}

function antigravityWindowAppliesToModel(windowId: string, model: string): boolean {
  const family = model.match(/^(gemini|claude|gpt)-/)?.[1];
  const pool = windowId.match(/^(gemini|claude|gpt|3p)-/)?.[1];
  return (
    pool === undefined ||
    family === undefined ||
    pool === family ||
    (pool === "3p" && (family === "claude" || family === "gpt"))
  );
}

/**
 * Another Antigravity account that can carry on the model a usage limit stopped: enabled, signed
 * in, offering the same model and not out of quota for it. The one with the most quota left wins;
 * accounts that report no quota come after those that do.
 */
export function findUsageLimitSwitchTarget(input: {
  readonly failedSelection: Pick<ModelSelection, "instanceId" | "model"> | null;
  readonly providers: ReadonlyArray<ServerProvider>;
  readonly now: number;
  readonly isInstanceEnabled?: (instanceId: ProviderInstanceId) => boolean;
}): UsageLimitSwitchTarget | null {
  const { failedSelection, now } = input;
  if (failedSelection === null) return null;
  const failed = input.providers.find(
    (provider) => provider.instanceId === failedSelection.instanceId,
  );
  if (failed?.driver !== "antigravity") return null;
  const candidates = input.providers.flatMap((provider, order) => {
    if (
      provider.driver !== failed.driver ||
      provider.instanceId === failed.instanceId ||
      !provider.enabled ||
      !provider.installed ||
      provider.status === "error" ||
      provider.auth.status === "unauthenticated" ||
      !isProviderAvailable(provider) ||
      !provider.models.some((model) => model.slug === failedSelection.model) ||
      exhaustedUsageWindow(provider, now, failedSelection.model) !== undefined ||
      (input.isInstanceEnabled !== undefined && !input.isInstanceEnabled(provider.instanceId))
    ) {
      return [];
    }
    // Another model family's pool can be empty while this model's is not, so only rank by matching windows.
    const matchingWindows = (provider.usageLimits?.windows ?? []).filter((window) =>
      antigravityWindowAppliesToModel(window.id, failedSelection.model),
    );
    const remaining =
      matchingWindows.length === 0
        ? -1
        : Math.min(...matchingWindows.map((window) => windowRemaining(window, now)));
    return [{ provider, order, remaining }];
  });
  candidates.sort((a, b) => b.remaining - a.remaining || a.order - b.order);
  const best = candidates[0];
  return best === undefined
    ? null
    : {
        instanceId: best.provider.instanceId,
        model: failedSelection.model,
        displayName: resolveProviderInstanceDisplayName(best.provider),
      };
}
