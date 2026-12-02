import { msg } from "gt-react";
import { FoldVerticalIcon } from "lucide-react";

import { m, type MessageResolver } from "../../i18n/messages";
import { Button } from "../ui/button";
import type { ComposerBannerStackItem } from "./ComposerBannerStack";

/** Share of the model's context window past which a thread is worth compacting. */
export const LONG_THREAD_CONTEXT_SHARE = 0.7;
/** The mark used when the provider does not report its context window. */
export const LONG_THREAD_FALLBACK_TOKENS = 150_000;

/** Whether the latest turn's input has grown long enough to suggest `/compact`. */
export function isLongThreadContext(input: {
  readonly usedTokens: number;
  readonly maxTokens?: number | null | undefined;
}): boolean {
  const threshold =
    input.maxTokens != null && input.maxTokens > 0
      ? input.maxTokens * LONG_THREAD_CONTEXT_SHARE
      : LONG_THREAD_FALLBACK_TOKENS;
  return input.usedTokens > threshold;
}

/** Suggests compacting a long thread; the action sends `/compact`. */
export function longThreadCompactBannerItem(
  input: {
    readonly compactDisabled: boolean;
    readonly onCompact: () => void;
    readonly onDismiss: () => void;
  },
  resolve: MessageResolver = m,
): ComposerBannerStackItem {
  return {
    id: "long-thread-compact",
    variant: "info",
    icon: <FoldVerticalIcon />,
    title: resolve(
      msg("This conversation is getting long. Compacting it can make replies faster and sharper."),
    ),
    actions: (
      <Button size="xs" variant="ghost" disabled={input.compactDisabled} onClick={input.onCompact}>
        {resolve(msg("Compact conversation"))}
      </Button>
    ),
    dismissLabel: resolve(msg("Dismiss compaction suggestion")),
    onDismiss: input.onDismiss,
  };
}
