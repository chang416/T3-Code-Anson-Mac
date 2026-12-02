import { describe, expect, it, vi } from "vite-plus/test";
import { isValidElement, type ReactElement } from "react";

import { isLongThreadContext, longThreadCompactBannerItem } from "./LongThreadCompactBanner";

describe("isLongThreadContext", () => {
  it("suggests compacting past 70% of the context window", () => {
    expect(isLongThreadContext({ usedTokens: 139_000, maxTokens: 200_000 })).toBe(false);
    expect(isLongThreadContext({ usedTokens: 141_000, maxTokens: 200_000 })).toBe(true);
    expect(isLongThreadContext({ usedTokens: 710_000, maxTokens: 1_000_000 })).toBe(true);
  });

  it("falls back to 150k tokens without a context window", () => {
    expect(isLongThreadContext({ usedTokens: 149_000, maxTokens: null })).toBe(false);
    expect(isLongThreadContext({ usedTokens: 151_000, maxTokens: null })).toBe(true);
    expect(isLongThreadContext({ usedTokens: 151_000, maxTokens: 0 })).toBe(true);
  });
});

describe("longThreadCompactBannerItem", () => {
  it("compacts and dismisses through its callbacks", () => {
    const onCompact = vi.fn();
    const onDismiss = vi.fn();
    const item = longThreadCompactBannerItem({ compactDisabled: false, onCompact, onDismiss });
    expect(item.title).toBe(
      "This conversation is getting long. Compacting it can make replies faster and sharper.",
    );
    const button = item.actions as ReactElement<{
      onClick: () => void;
      disabled: boolean;
      children: string;
    }>;
    expect(isValidElement(button)).toBe(true);
    expect(button.props.children).toBe("Compact conversation");
    button.props.onClick();
    expect(onCompact).toHaveBeenCalledOnce();
    item.onDismiss?.();
    expect(onDismiss).toHaveBeenCalledOnce();
  });

  it("disables the action while compaction cannot run", () => {
    const item = longThreadCompactBannerItem({
      compactDisabled: true,
      onCompact: () => {},
      onDismiss: () => {},
    });
    expect((item.actions as ReactElement<{ disabled: boolean }>).props.disabled).toBe(true);
  });
});
