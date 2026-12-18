import { For, Show } from "@solidjs/web";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import {
  applyGuardedPull,
  busyAction,
  guardLoading,
  guardRepoName,
  guardReport,
  setGuardRepoName,
} from "~/store";

/** Supply-chain security inspection modal shown before pulling any agent-rules repo. */
export default function GuardModal() {
  const open = () => guardRepoName() !== null;
  const report = () => guardReport();
  const repo = () => guardRepoName() ?? "";

  return (
    <Dialog
      open={open()}
      onOpenChange={(isOpen) => {
        if (!isOpen) setGuardRepoName(null);
      }}
    >
      <DialogContent class="max-w-3xl">
        <DialogHeader>
          <DialogTitle>Remote Guard Inspection — {repo()}</DialogTitle>
          <DialogDescription>
            Every incoming commit in an agent-rules repository is inspected before merge so hidden prompt-injection payloads or unreviewed skill edits cannot land silently.
          </DialogDescription>
        </DialogHeader>

        <Show
          when={!guardLoading()}
          fallback={
            <div class="space-y-3 py-4">
              <div class="arm-skel arm-skel-strong h-6 w-48" />
              <div class="arm-skel h-20 w-full" />
              <div class="arm-skel h-24 w-full" />
            </div>
          }
        >
          <Show when={report()}>
            {(rep) => (
              <div class="space-y-4">
                <div class="flex flex-wrap items-center gap-2">
                  <Badge
                    variant={
                      rep().status === "blocked"
                        ? "danger"
                        : rep().status === "clean" || rep().status === "pass"
                          ? "success"
                          : "info"
                    }
                  >
                    {rep().status.toUpperCase()}
                  </Badge>
                  <span class="font-mono text-xs text-muted-foreground">
                    {rep().baseRef} -&gt; {rep().targetRef} ({rep().incomingCount} incoming)
                  </span>
                  <Show when={!rep().guardPresenceOk}>
                    <Badge variant="warning">Guard missing upstream</Badge>
                  </Show>
                </div>

                <Show when={rep().error}>
                  <div class="rounded-md border border-status-error/40 bg-status-error/10 p-3 text-xs text-status-error">
                    {rep().error}
                  </div>
                </Show>

                <Show when={rep().commits.length > 0}>
                  <div>
                    <h3 class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                      Incoming commits
                    </h3>
                    <div class="mt-1.5 max-h-40 space-y-1 overflow-y-auto rounded-md border border-border-subtle bg-surface-0 p-2 font-mono text-xs">
                      <For each={rep().commits}>
                        {(commit) => (
                          <div class="flex items-baseline gap-2">
                            <span class="shrink-0 text-link">{commit.sha.slice(0, 8)}</span>
                            <span class="min-w-0 flex-1 truncate">{commit.subject}</span>
                            <span class="shrink-0 text-muted-foreground">{commit.author}</span>
                          </div>
                        )}
                      </For>
                    </div>
                  </div>
                </Show>

                <Show when={rep().findings.length > 0}>
                  <div>
                    <h3 class="text-xs font-semibold uppercase tracking-wide text-status-error">
                      Security findings ({rep().findings.length})
                    </h3>
                    <div class="mt-1.5 max-h-48 space-y-2 overflow-y-auto">
                      <For each={rep().findings}>
                        {(finding) => (
                          <div class="rounded-md border border-status-error/40 bg-status-error/10 p-2.5 text-xs">
                            <div class="flex items-center gap-2 font-medium text-status-error">
                              <span>{finding.severity.toUpperCase()}</span>
                              <span class="font-mono">{finding.category}</span>
                              <span class="font-mono text-muted-foreground">
                                {finding.file}:{finding.line}
                              </span>
                            </div>
                            <p class="mt-1 text-foreground">{finding.reason}</p>
                            <Show when={finding.snippet}>
                              <pre class="mt-1 overflow-x-auto rounded bg-surface-0 p-1.5 font-mono text-[11px] text-muted-foreground">
                                {finding.snippet}
                              </pre>
                            </Show>
                          </div>
                        )}
                      </For>
                    </div>
                  </div>
                </Show>

                <Show when={rep().diffStat || rep().diffPreview}>
                  <div>
                    <h3 class="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                      Diff summary
                    </h3>
                    <pre class="mt-1.5 max-h-48 overflow-auto rounded-md border border-border-subtle bg-terminal p-2.5 font-mono text-[11px] text-terminal-foreground">
                      {[rep().diffStat, rep().diffPreview].filter(Boolean).join("\n\n")}
                    </pre>
                  </div>
                </Show>
              </div>
            )}
          </Show>
        </Show>

        <DialogFooter>
          <Button variant="outline" onClick={() => setGuardRepoName(null)}>
            Close
          </Button>
          <Show when={report() && report()!.status === "blocked"}>
            <Button
              variant="destructive"
              disabled={Boolean(busyAction())}
              onClick={() => void applyGuardedPull(repo(), true)}
            >
              Override &amp; Pull Anyway
            </Button>
          </Show>
          <Show when={report() && (report()!.status === "pass" || report()!.status === "clean")}>
            <Button
              disabled={Boolean(busyAction()) || report()!.incomingCount === 0}
              onClick={() => void applyGuardedPull(repo(), false)}
            >
              {report()!.incomingCount === 0 ? "Already Up to Date" : "Pull Verified Changes"}
            </Button>
          </Show>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
