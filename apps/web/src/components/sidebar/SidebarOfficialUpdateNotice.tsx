import { useGT } from "gt-react";
import { ArrowUpCircleIcon, ChevronDownIcon, XIcon } from "lucide-react";
import { useEffect, useState } from "react";

import { cn } from "~/lib/utils";

/**
 * Anson 版：官方更新提醒。
 * App 打開時請本機的更新提醒服務（~/.local/share/t3-update-watch，127.0.0.1:27462）檢查
 * GitHub 上的官方正式版；有新版就在左欄顯示，摘要由 OpenCode 免費模型寫成繁中。
 * 只提醒，不會自動更新；要更新就請 agent 把自編版套到新版重編。
 */
const WATCH_URL = "http://127.0.0.1:27462";
const DISMISS_KEY = "anson:official-update-dismissed";
/** Sidebar remounts (window switches, layout changes) reuse a recent answer instead of re-asking. */
const RECHECK_AFTER_MS = 10 * 60_000;
let lastAnswer: { readonly status: WatchStatus; readonly at: number } | null = null;
let lastFailureAt = 0;

interface WatchStatus {
  readonly state: string;
  readonly base?: string;
  readonly latest?: string;
  readonly versions?: ReadonlyArray<string>;
  readonly summary?: ReadonlyArray<string>;
  readonly summaryModel?: string | null;
  readonly hint?: string;
  readonly releaseUrl?: string;
}

function readDismissed(): string | null {
  try {
    return window.localStorage.getItem(DISMISS_KEY);
  } catch {
    return null;
  }
}

export function SidebarOfficialUpdateNotice() {
  const gt = useGT();
  const [status, setStatus] = useState<WatchStatus | null>(() => lastAnswer?.status ?? null);
  const [unreachable, setUnreachable] = useState(false);
  const [open, setOpen] = useState(false);
  const [dismissed, setDismissed] = useState<string | null>(readDismissed);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- polls the local update-watch service (outside React) while mounted, with a timer and abort controller cleared on unmount
  useEffect(() => {
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let activeController: AbortController | null = null;
    const poll = async (first: boolean) => {
      activeController?.abort();
      const controller = new AbortController();
      activeController = controller;
      let timedOut = false;
      const timeout = setTimeout(() => {
        timedOut = true;
        controller.abort();
      }, 3000);
      try {
        const response = await fetch(`${WATCH_URL}/${first ? "check" : "status"}`, {
          method: first ? "POST" : "GET",
          signal: controller.signal,
        });
        clearTimeout(timeout);
        if (!response.ok) {
          lastFailureAt = Date.now();
          if (!cancelled) setUnreachable(true);
          return;
        }
        const next = (await response.json()) as WatchStatus;
        if (next.state !== "checking") lastAnswer = { status: next, at: Date.now() };
        if (cancelled) return;
        setUnreachable(false);
        setStatus(next);
        if (next.state === "checking") timer = setTimeout(() => void poll(false), 5000);
      } catch {
        clearTimeout(timeout);
        if (!cancelled && (timedOut || !controller.signal.aborted)) {
          lastFailureAt = Date.now();
          setUnreachable(true);
        }
      }
    };
    const now = Date.now();
    const fresh = lastAnswer !== null && now - lastAnswer.at < RECHECK_AFTER_MS;
    // The watch service is optional; when it is off, do not knock again on every mount.
    const recentlyFailed = now - lastFailureAt < RECHECK_AFTER_MS;
    if (!fresh && !recentlyFailed) void poll(true);
    return () => {
      cancelled = true;
      activeController?.abort();
      if (timer) clearTimeout(timer);
    };
  }, []);

  if (!status || status.state !== "update" || !status.latest || dismissed === status.latest) {
    return null;
  }
  const latest = status.latest;
  const dismiss = () => {
    try {
      window.localStorage.setItem(DISMISS_KEY, latest);
    } catch {
      // 存不了就只在這次隱藏。
    }
    setDismissed(latest);
  };

  return (
    <div
      data-update-watch-state={unreachable ? "unreachable" : status.state}
      className="mx-1 mb-1 rounded-(--control-radius) border border-sidebar-border bg-sidebar-control-surface text-xs text-sidebar-foreground"
    >
      <div className="flex items-center gap-1 pr-1">
        <button
          type="button"
          aria-expanded={open}
          onClick={() => setOpen((value) => !value)}
          className="flex min-w-0 flex-1 cursor-pointer items-center gap-2 rounded-(--control-radius) px-2.5 py-2 text-left outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
        >
          <ArrowUpCircleIcon aria-hidden className="size-3.5 shrink-0 text-accent" />
          <span className="min-w-0 flex-1 truncate font-medium">
            {gt("Official update {latest} available (current: {base})", {
              latest,
              base: status.base ?? "?",
            })}
          </span>
          <ChevronDownIcon
            aria-hidden
            className={cn(
              "size-3.5 shrink-0 text-sidebar-muted-foreground transition-transform",
              !open && "-rotate-90",
            )}
          />
        </button>
        <button
          type="button"
          aria-label={gt("Dismiss this update notice")}
          onClick={dismiss}
          className="flex size-6 shrink-0 cursor-pointer items-center justify-center rounded-(--control-radius) text-sidebar-muted-foreground outline-none hover:bg-sidebar-row-hover hover:text-sidebar-foreground"
        >
          <XIcon aria-hidden className="size-3" />
        </button>
      </div>
      {open ? (
        <div className="flex flex-col gap-1.5 px-2.5 pb-2.5">
          {status.versions && status.versions.length > 1 ? (
            <p className="text-sidebar-muted-foreground">
              {gt("{count} releases in between: {versions}", {
                count: status.versions.length,
                versions: status.versions.join(", "),
              })}
            </p>
          ) : null}
          <ul className="flex flex-col gap-1">
            {(status.summary ?? []).map((line) => (
              <li key={line} className="leading-snug">
                {line}
              </li>
            ))}
          </ul>
          {status.hint ? <p className="text-sidebar-muted-foreground">{status.hint}</p> : null}
          <p className="text-sidebar-muted-foreground">
            {status.summaryModel
              ? gt("Summary: {model}", { model: status.summaryModel })
              : gt("Summary unavailable; showing official release titles")}
            {status.releaseUrl ? (
              <>
                {" · "}
                <a
                  href={status.releaseUrl}
                  target="_blank"
                  rel="noreferrer"
                  className="underline underline-offset-2 hover:text-sidebar-foreground"
                >
                  {gt("View release notes")}
                </a>
              </>
            ) : null}
          </p>
        </div>
      ) : null}
    </div>
  );
}
