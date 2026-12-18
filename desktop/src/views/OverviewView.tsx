import { For, Show } from "@solidjs/web";
import { cleanScratch, openPath, runCompose } from "~/api";
import { SkeletonSlot } from "~/components/SkeletonSlot";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "~/components/ui/card";
import {
  booting,
  busyAction,
  connected,
  navigate,
  refreshStatus,
  requestGuardedPullDialog,
  runFetchRemotes,
  runHarnessSync,
  runPushRepo,
  setInstallModalOpen,
  setNotice,
  setSelectedHarness,
  status,
} from "~/store";

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function repoVariant(r: { behind: number; ahead: number; dirty: boolean; lastError: string }) {
  if (r.lastError) return "danger" as const;
  if (r.behind > 0) return "warning" as const;
  if (r.ahead > 0 || r.dirty) return "info" as const;
  return "success" as const;
}

function harnessVariant(driftState: string) {
  if (driftState === "in-sync") return "success" as const;
  if (driftState === "behind") return "warning" as const;
  if (driftState === "ahead-or-diverged") return "danger" as const;
  return "subtle" as const;
}

export default function OverviewView() {
  const snap = () => status();
  const isLoading = () => booting() && !snap();

  const driftedHarnesses = () => (snap()?.harnesses ?? []).filter((h) => h.driftState !== "in-sync");
  const dirtyOrBehindRepos = () => (snap()?.repos ?? []).filter((r) => r.behind > 0 || r.ahead > 0 || r.dirty);
  const matrixIssues = () =>
    (snap()?.matrix ?? []).filter((m) => m.state === "missing" || m.state === "broken" || m.state === "wrong-target");

  const handleCompose = async () => {
    try {
      const res = await runCompose();
      await refreshStatus();
      setNotice({ kind: "ok", text: `Composed rules (${res.profile}) -> ${res.composedPath}` });
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  const handleQuickClean = async () => {
    try {
      const res = await cleanScratch(7, false);
      await refreshStatus();
      setNotice({ kind: "ok", text: `Pruned ${res.removed.length} old scratch item(s), freed ${formatBytes(res.freedBytes)}.` });
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  return (
    <div class="mx-auto flex max-w-6xl flex-col gap-6">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="font-display text-2xl font-semibold tracking-tight">Overview</h1>
          <p class="mt-1 text-sm text-muted-foreground">
            Cataloging, guarding, composing, and syncing layered agent rules, skills, and AgentWorkspace state across local harnesses.
          </p>
        </div>
        <div class="flex flex-wrap items-center gap-2">
          <Button variant="outline" size="sm" disabled={Boolean(busyAction())} onClick={() => void refreshStatus()}>
            Refresh
          </Button>
          <Button variant="outline" size="sm" disabled={Boolean(busyAction())} onClick={() => void runFetchRemotes()}>
            Fetch Remotes
          </Button>
          <Button size="sm" disabled={Boolean(busyAction())} onClick={() => void runHarnessSync({ all: true })}>
            Sync All Harnesses
          </Button>
          <Button variant="secondary" size="sm" disabled={Boolean(busyAction())} onClick={() => void handleCompose()}>
            Compose Rules
          </Button>
          <Button variant="outline" size="sm" onClick={() => setInstallModalOpen(true)}>
            Install / Seed Agent
          </Button>
        </div>
      </header>

      {/* Hero status metrics */}
      <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <SkeletonSlot loading={isLoading()} class="h-[104px]">
          <Card>
            <CardHeader class="pb-2">
              <CardDescription>Engine &amp; Profile</CardDescription>
              <CardTitle class="flex items-center justify-between text-base">
                <span>{snap()?.config.activeProfile || "default"}</span>
                <Badge variant={connected() ? "success" : "danger"}>{connected() ? "Live" : "Offline"}</Badge>
              </CardTitle>
            </CardHeader>
            <CardContent class="text-xs text-muted-foreground">
              {snap()?.hostname || "localhost"} • {snap()?.watchStatus || "idle"}
            </CardContent>
          </Card>
        </SkeletonSlot>

        <SkeletonSlot loading={isLoading()} class="h-[104px]">
          <Card>
            <CardHeader class="pb-2">
              <CardDescription>Rules Repos</CardDescription>
              <CardTitle class="flex items-center justify-between text-base">
                <span>{snap()?.repos.length ?? 0} tracked</span>
                <Badge variant={dirtyOrBehindRepos().length > 0 ? "warning" : "success"}>
                  {dirtyOrBehindRepos().length > 0 ? `${dirtyOrBehindRepos().length} pending` : "Clean"}
                </Badge>
              </CardTitle>
            </CardHeader>
            <CardContent class="text-xs text-muted-foreground">
              Remote fetch &amp; pre-pull injection guard
            </CardContent>
          </Card>
        </SkeletonSlot>

        <SkeletonSlot loading={isLoading()} class="h-[104px]">
          <Card>
            <CardHeader class="pb-2">
              <CardDescription>Harnesses &amp; Skills</CardDescription>
              <CardTitle class="flex items-center justify-between text-base">
                <span>{snap()?.harnesses.length ?? 0} harnesses</span>
                <Badge variant={driftedHarnesses().length + matrixIssues().length > 0 ? "warning" : "success"}>
                  {driftedHarnesses().length > 0
                    ? `${driftedHarnesses().length} drifted`
                    : matrixIssues().length > 0
                      ? `${matrixIssues().length} broken link(s)`
                      : "Synced"}
                </Badge>
              </CardTitle>
            </CardHeader>
            <CardContent class="text-xs text-muted-foreground">
              {snap()?.skills.length ?? 0} skills audited across discovery roots
            </CardContent>
          </Card>
        </SkeletonSlot>

        <SkeletonSlot loading={isLoading()} class="h-[104px]">
          <Card>
            <CardHeader class="pb-2">
              <CardDescription>AgentWorkspace Scratch</CardDescription>
              <CardTitle class="flex items-center justify-between text-base">
                <span>{formatBytes(snap()?.workspace.totalScratchBytes ?? 0)}</span>
                <Badge variant={snap()?.workspace.linkHealthy ? "success" : "warning"}>
                  {snap()?.workspace.linkHealthy ? "Junction OK" : "Check Link"}
                </Badge>
              </CardTitle>
            </CardHeader>
            <CardContent class="flex items-center justify-between gap-2 text-xs text-muted-foreground">
              <span>{snap()?.workspace.totalScratchFiles ?? 0} files</span>
              <Show when={(snap()?.workspace.totalScratchFiles ?? 0) > 0}>
                <button
                  type="button"
                  class="text-link underline underline-offset-2 hover:text-link-hover"
                  onClick={() => void handleQuickClean()}
                >
                  Prune &gt;7d
                </button>
              </Show>
            </CardContent>
          </Card>
        </SkeletonSlot>
      </div>

      {/* Repos & Harnesses summaries */}
      <div class="grid gap-4 lg:grid-cols-2">
        <SkeletonSlot loading={isLoading()} class="h-[260px]">
          <Card>
            <CardHeader class="flex flex-row items-center justify-between gap-2">
              <div>
                <CardTitle>Tracked Rules Repos</CardTitle>
                <CardDescription>Always inspect incoming diffs before pulling.</CardDescription>
              </div>
              <Button variant="ghost" size="xs" onClick={() => navigate("rules")}>
                Open Rules &amp; Layers
              </Button>
            </CardHeader>
            <CardContent class="space-y-2.5">
              <For each={snap()?.repos ?? []}>
                {(repo) => (
                  <div class="flex flex-wrap items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-2">
                    <div class="min-w-0 flex-1">
                      <div class="flex items-center gap-2">
                        <span class="truncate text-sm font-medium">{repo.name}</span>
                        <Badge variant={repoVariant(repo)}>
                          {repo.behind > 0
                            ? `${repo.behind} behind`
                            : repo.ahead > 0
                              ? `${repo.ahead} ahead`
                              : repo.dirty
                                ? "dirty"
                                : "synced"}
                        </Badge>
                      </div>
                      <div class="truncate font-mono text-[11px] text-muted-foreground">
                        {repo.branch} • {repo.head || "-"} {repo.remoteHead && repo.remoteHead !== repo.head ? `-> ${repo.remoteHead}` : ""}
                      </div>
                    </div>
                    <div class="flex shrink-0 items-center gap-1.5">
                      <Button
                        variant="outline"
                        size="xs"
                        disabled={Boolean(busyAction())}
                        onClick={() => void requestGuardedPullDialog(repo.name)}
                      >
                        {repo.behind > 0 ? "Guard & Pull" : "Inspect"}
                      </Button>
                      <Show when={repo.ahead > 0}>
                        <Button variant="default" size="xs" disabled={Boolean(busyAction())} onClick={() => void runPushRepo(repo.name)}>
                          Push
                        </Button>
                      </Show>
                    </div>
                  </div>
                )}
              </For>
              <Show when={(snap()?.repos.length ?? 0) === 0}>
                <p class="text-xs text-muted-foreground">No tracked repos discovered yet.</p>
              </Show>
            </CardContent>
          </Card>
        </SkeletonSlot>

        <SkeletonSlot loading={isLoading()} class="h-[260px]">
          <Card>
            <CardHeader class="flex flex-row items-center justify-between gap-2">
              <div>
                <CardTitle>AI Harness Drift</CardTitle>
                <CardDescription>Skills links and rules stamped in harness.md.</CardDescription>
              </div>
              <Button variant="ghost" size="xs" onClick={() => navigate("harnesses")}>
                Manage Harnesses
              </Button>
            </CardHeader>
            <CardContent class="space-y-2.5">
              <For each={snap()?.harnesses ?? []}>
                {(h) => (
                  <div class="flex flex-wrap items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-2">
                    <div class="min-w-0 flex-1">
                      <div class="flex items-center gap-2">
                        <button
                          type="button"
                          class="text-sm font-medium capitalize hover:text-link"
                          onClick={() => {
                            setSelectedHarness(h.name);
                            navigate("harnesses");
                          }}
                        >
                          {h.name}
                        </button>
                        <Badge variant={harnessVariant(h.driftState)}>{h.driftState}</Badge>
                        <Show when={h.commitsBehind > 0}>
                          <span class="text-xs text-status-push">+{h.commitsBehind} commits</span>
                        </Show>
                      </div>
                      <div class="truncate font-mono text-[11px] text-muted-foreground">
                        {h.syncedSha ? h.syncedSha.slice(0, 8) : "unstamped"} • {h.syncedLabel || "no stamp"}
                      </div>
                    </div>
                    <div class="flex shrink-0 items-center gap-1.5">
                      <Button
                        variant={h.driftState === "behind" ? "default" : "outline"}
                        size="xs"
                        disabled={Boolean(busyAction())}
                        onClick={() => void runHarnessSync({ harness: h.name })}
                      >
                        Sync
                      </Button>
                    </div>
                  </div>
                )}
              </For>
            </CardContent>
          </Card>
        </SkeletonSlot>
      </div>

      {/* Prerequisites */}
      <SkeletonSlot loading={isLoading()} class="h-[160px]">
        <Card>
          <CardHeader class="flex flex-row items-center justify-between gap-2">
            <div>
              <CardTitle>Workstation Checks</CardTitle>
              <CardDescription>Host environment, Windows PATH truncation, and harness registry checks.</CardDescription>
            </div>
            <Show when={snap()?.config.harnessMdPath}>
              {(p) => (
                <Button variant="outline" size="xs" onClick={() => void openPath(p())}>
                  Open harness.md
                </Button>
              )}
            </Show>
          </CardHeader>
          <CardContent class="grid gap-2.5 sm:grid-cols-2 lg:grid-cols-3">
            <For each={snap()?.prereqs.checks ?? []}>
              {(check) => (
                <div class="rounded-md border border-border-subtle bg-surface-0 p-3">
                  <div class="flex items-center justify-between gap-2">
                    <span class="text-xs font-semibold">{check.title}</span>
                    <Badge
                      variant={
                        check.status === "ok" ? "success" : check.status === "warn" ? "warning" : "danger"
                      }
                    >
                      {check.status}
                    </Badge>
                  </div>
                  <p class="mt-1 text-xs text-muted-foreground">{check.detail}</p>
                </div>
              )}
            </For>
          </CardContent>
        </Card>
      </SkeletonSlot>
    </div>
  );
}
