import type { ServerProvider } from "@t3tools/contracts";
import { msg, useMessages } from "gt-react";

import { useNowMinute } from "../../hooks/useNowMinute";
import { cn } from "~/lib/utils";
import { providerQuotaSignal, type ProviderQuotaSignal } from "./providerQuota.logic";

const QUOTA_DOT_CLASS = {
  ok: "bg-success",
  low: "bg-warning",
  out: "bg-destructive",
} as const;

/** The quota a provider instance has left, read at the current minute; null when unknown. */
export function useProviderQuotaSignal(
  provider: Pick<ServerProvider, "usageLimits" | "status">,
): ProviderQuotaSignal | null {
  const nowMinute = useNowMinute();
  return providerQuotaSignal(provider, Date.parse(`${nowMinute}:00Z`));
}

/** A green, orange or red dot in the corner of a provider icon. */
export function ProviderQuotaDot(props: { quota: ProviderQuotaSignal }) {
  return (
    <span
      aria-hidden="true"
      data-quota-level={props.quota.level}
      className={cn(
        "pointer-events-none absolute top-0.5 left-0.5 z-40 size-2 rounded-full ring-2 ring-background",
        QUOTA_DOT_CLASS[props.quota.level],
      )}
    />
  );
}

/** The share of quota left, per window when there are several, for the icon's tooltip. */
export function ProviderQuotaTooltipLines(props: { quota: ProviderQuotaSignal }) {
  const { quota } = props;
  const m = useMessages();
  return (
    <span className="mt-0.5 block text-muted-foreground">
      {quota.windows.length === 1
        ? m(msg("{percent}% of quota left", { percent: quota.remainingPercent }))
        : quota.windows.map((window) => (
            <span key={window.label} className="block">
              {m(
                msg("{window}: {percent}% left", {
                  window: window.label,
                  percent: window.remainingPercent,
                }),
              )}
            </span>
          ))}
    </span>
  );
}
