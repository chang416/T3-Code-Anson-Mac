import { useGT } from "gt-react";
import { ListTodoIcon, SquareCheckIcon, SquareIcon } from "lucide-react";
import { useState } from "react";

import { cn } from "~/lib/utils";
import { Collapsible, CollapsiblePanel, CollapsibleTrigger } from "../ui/collapsible";
import { ComposerBanner } from "./ComposerBanner";
import type { ComposerTaskChecklist as Checklist } from "./ComposerTaskChecklist.logic";

/** The agent's todo list, pinned above the composer like Claude Code's task list. */
export function ComposerTaskChecklist({ checklist }: { readonly checklist: Checklist }) {
  const gt = useGT();
  const [collapsed, setCollapsed] = useState(false);
  const current =
    checklist.steps.find((step) => step.status === "running") ??
    checklist.steps.find((step) => step.status === "pending");
  return (
    <ComposerBanner.Attachment>
      <ComposerBanner.Root data-chat-composer-task-checklist="true">
        <Collapsible open={!collapsed} onOpenChange={(open) => setCollapsed(!open)}>
          <CollapsibleTrigger
            render={<ComposerBanner.Row render={<button type="button" />} />}
            title={collapsed ? gt("Show") : gt("Hide")}
            className="pe-2"
          >
            <ComposerBanner.Icon>
              <ListTodoIcon />
            </ComposerBanner.Icon>
            <ComposerBanner.Content>
              <span className="flex-none font-medium text-foreground/85">
                {gt("Tasks {done}/{total}", {
                  done: checklist.done,
                  total: checklist.steps.length,
                })}
              </span>
              {collapsed && current ? (
                <>
                  <ComposerBanner.Separator />
                  <span className="min-w-0 truncate text-muted-foreground">{current.text}</span>
                </>
              ) : null}
            </ComposerBanner.Content>
            <ComposerBanner.Actions>
              <ComposerBanner.ToggleIcon expanded={!collapsed} />
            </ComposerBanner.Actions>
          </CollapsibleTrigger>
          <CollapsiblePanel>
            <ComposerBanner.Scroll className="max-h-[min(14rem,30dvh)]">
              <ol className="grid gap-0.5 ps-2 pe-3 pb-1 sm:ps-1.5">
                {checklist.steps.map((step) => (
                  <li
                    key={step.id}
                    data-task-status={step.status}
                    className="grid grid-cols-[var(--composer-banner-icon-column)_minmax(0,1fr)] items-start leading-5"
                  >
                    <span aria-hidden className="flex h-5 items-center justify-center">
                      {step.status === "completed" ? (
                        <SquareCheckIcon className="size-3.5 text-success" />
                      ) : (
                        <SquareIcon
                          className={cn(
                            "size-3.5",
                            step.status === "running"
                              ? "fill-current text-primary"
                              : "text-muted-foreground/70",
                          )}
                        />
                      )}
                    </span>
                    <span
                      className={cn(
                        "min-w-0 wrap-anywhere",
                        step.status === "completed" && "text-muted-foreground line-through",
                        step.status === "running" && "font-medium text-foreground",
                        step.status === "pending" && "text-foreground/75",
                      )}
                    >
                      {step.text}
                    </span>
                  </li>
                ))}
              </ol>
            </ComposerBanner.Scroll>
          </CollapsiblePanel>
        </Collapsible>
      </ComposerBanner.Root>
    </ComposerBanner.Attachment>
  );
}
