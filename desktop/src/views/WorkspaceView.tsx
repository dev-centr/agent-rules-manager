import { createSignal } from "solid-js";
import { For, Show } from "@solidjs/web";
import { cleanScratch, openPath, revealPath } from "~/api";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "~/components/ui/card";
import { busyAction, refreshStatus, setNotice, status } from "~/store";

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export default function WorkspaceView() {
  const ws = () => status()?.workspace;
  const [olderThanDays, setOlderThanDays] = createSignal(7);
  const [dryPreview, setDryPreview] = createSignal<string | null>(null);
  const [selectedSession, setSelectedSession] = createSignal<string | null>(null);

  const runPrune = async (dryRun: boolean) => {
    try {
      const res = await cleanScratch(olderThanDays(), dryRun);
      if (dryRun) {
        setDryPreview(
          `Dry run (>=${res.olderThanDays}d): ${res.removed.length} item(s), ${formatBytes(res.freedBytes)} recoverable.`,
        );
      } else {
        setDryPreview(null);
        await refreshStatus();
        setNotice({
          kind: "ok",
          text: `Cleaned ${res.removed.length} scratch item(s), freed ${formatBytes(res.freedBytes)}.`,
        });
      }
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  const activeSession = () =>
    (ws()?.sessions ?? []).find((s) => s.chatId === selectedSession()) ?? ws()?.sessions?.[0] ?? null;

  return (
    <div class="mx-auto flex max-w-6xl flex-col gap-5">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="font-display text-2xl font-semibold tracking-tight">AgentWorkspace</h1>
          <p class="mt-1 text-sm text-muted-foreground">
            Global utilities, safe scratch retention, active session plan stacks, and harness storage boundaries.
          </p>
        </div>
        <Show when={ws()?.rootPath}>
          {(root) => (
            <div class="flex gap-2">
              <Button variant="outline" size="sm" onClick={() => void openPath(root())}>
                Open Workspace Root
              </Button>
              <Show when={ws()?.harnessRegistryExists}>
                <Button variant="outline" size="sm" onClick={() => void openPath(ws()!.harnessRegistryPath)}>
                  Open harness.md
                </Button>
              </Show>
            </div>
          )}
        </Show>
      </header>

      {/* Junction & root health */}
      <Card>
        <CardHeader class="pb-2">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <CardTitle class="text-base">Workspace Paths &amp; Junction</CardTitle>
            <Badge variant={ws()?.linkHealthy ? "success" : "warning"}>
              {ws()?.linkHealthy ? "Junction Healthy" : "Needs Attention"}
            </Badge>
          </div>
          <CardDescription class="font-mono text-xs">
            Canonical root: {ws()?.rootPath || "-"} | User junction: {ws()?.linkPath || "-"}
          </CardDescription>
        </CardHeader>
      </Card>

      {/* Utilities + Scratch */}
      <div class="grid gap-4 lg:grid-cols-2">
        <Card>
          <CardHeader class="pb-2">
            <CardTitle class="text-base">Utilities ({ws()?.utilities.length ?? 0})</CardTitle>
            <CardDescription>Machine-global agent helper toolkits under AgentWorkspace/utilities.</CardDescription>
          </CardHeader>
          <CardContent class="space-y-2">
            <For each={ws()?.utilities ?? []}>
              {(u) => (
                <div class="flex items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-2">
                  <div class="min-w-0 flex-1">
                    <div class="text-sm font-medium">{u.name}</div>
                    <div class="text-xs text-muted-foreground">
                      {u.fileCount} files • {formatBytes(u.sizeBytes)}
                      <Show when={u.binaries.length > 0}> • bins: {u.binaries.join(", ")}</Show>
                    </div>
                  </div>
                  <Button variant="outline" size="xs" onClick={() => void revealPath(u.path)}>
                    Reveal
                  </Button>
                </div>
              )}
            </For>
            <Show when={(ws()?.utilities.length ?? 0) === 0}>
              <p class="text-xs text-muted-foreground">No utilities installed.</p>
            </Show>
          </CardContent>
        </Card>

        <Card>
          <CardHeader class="pb-2">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div>
                <CardTitle class="text-base">Scratch Retention</CardTitle>
                <CardDescription>
                  Total: {formatBytes(ws()?.totalScratchBytes ?? 0)} across {ws()?.totalScratchFiles ?? 0} files
                </CardDescription>
              </div>
              <div class="flex items-center gap-1.5">
                <select
                  aria-label="Minimum age in days"
                  class="h-8 rounded-md border border-input bg-surface-1 px-2 text-xs"
                  value={olderThanDays()}
                  onChange={(e) => setOlderThanDays(Number(e.currentTarget.value))}
                >
                  <option value={1}>&gt;= 1 day</option>
                  <option value={7}>&gt;= 7 days</option>
                  <option value={14}>&gt;= 14 days</option>
                  <option value={30}>&gt;= 30 days</option>
                </select>
                <Button variant="outline" size="xs" disabled={Boolean(busyAction())} onClick={() => void runPrune(true)}>
                  Dry Run
                </Button>
                <Button variant="destructive" size="xs" disabled={Boolean(busyAction())} onClick={() => void runPrune(false)}>
                  Clean
                </Button>
              </div>
            </div>
          </CardHeader>
          <CardContent class="space-y-2">
            <Show when={dryPreview()}>
              <div class="rounded-md border border-status-paused/40 bg-status-paused/10 p-2 text-xs">
                {dryPreview()}
              </div>
            </Show>
            <div class="max-h-56 space-y-1.5 overflow-y-auto">
              <For each={ws()?.scratchBuckets ?? []}>
                {(b) => (
                  <div class="flex items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-1.5 text-xs">
                    <div class="min-w-0 flex-1">
                      <div class="truncate font-mono font-medium">{b.name}</div>
                      <div class="text-muted-foreground">
                        {formatBytes(b.sizeBytes)} • {b.fileCount} file(s) • {b.ageDays}d old
                      </div>
                    </div>
                    <Button variant="ghost" size="xs" onClick={() => void revealPath(b.path)}>
                      Reveal
                    </Button>
                  </div>
                )}
              </For>
              <Show when={(ws()?.scratchBuckets.length ?? 0) === 0}>
                <p class="text-xs text-muted-foreground">Scratch folder is empty.</p>
              </Show>
            </div>
          </CardContent>
        </Card>
      </div>

      {/* Sessions & Spill roots */}
      <div class="grid gap-4 lg:grid-cols-2">
        <Card>
          <CardHeader class="pb-2">
            <CardTitle class="text-base">Sessions &amp; Plan Stacks ({ws()?.totalSessionCount ?? 0})</CardTitle>
            <CardDescription>Open outcomes in AgentWorkspace/sessions/&lt;chat-id&gt;/plan-stack.kdl.</CardDescription>
          </CardHeader>
          <CardContent class="space-y-3">
            <div class="flex flex-wrap gap-1.5">
              <For each={ws()?.sessions ?? []}>
                {(s) => (
                  <Button
                    variant={activeSession()?.chatId === s.chatId ? "default" : "outline"}
                    size="xs"
                    class="font-mono"
                    onClick={() => setSelectedSession(s.chatId)}
                  >
                    {s.chatId.slice(0, 12)}
                  </Button>
                )}
              </For>
            </div>
            <Show when={activeSession()}>
              {(s) => (
                <div class="space-y-2">
                  <div class="flex items-center justify-between text-xs text-muted-foreground">
                    <span class="font-mono">{s().path}</span>
                    <Button variant="outline" size="xs" onClick={() => void openPath(s().path)}>
                      Open Folder
                    </Button>
                  </div>
                  <Show when={s().planStackPreview}>
                    <pre class="max-h-48 overflow-auto rounded-md border border-border-subtle bg-terminal p-2.5 font-mono text-[11px] text-terminal-foreground">
                      {s().planStackPreview}
                    </pre>
                  </Show>
                </div>
              )}
            </Show>
          </CardContent>
        </Card>

        <Card>
          <CardHeader class="pb-2">
            <CardTitle class="text-base">Harness Spill Roots (Read-only)</CardTitle>
            <CardDescription>
              Native harness directories observed for awareness; Engine never modifies harness internals.
            </CardDescription>
          </CardHeader>
          <CardContent class="space-y-2">
            <For each={ws()?.spillRoots ?? []}>
              {(sr) => (
                <div class="rounded-md border border-border-subtle bg-surface-0 p-2.5 text-xs">
                  <div class="flex items-center justify-between">
                    <span class="font-semibold capitalize">{sr.harness}</span>
                    <Badge variant="subtle">Read-only</Badge>
                  </div>
                  <div class="mt-0.5 break-all font-mono text-[11px] text-muted-foreground">{sr.spillRoot}</div>
                  <p class="mt-1 text-muted-foreground">{sr.note}</p>
                </div>
              )}
            </For>
          </CardContent>
        </Card>
      </div>
    </div>
  );
}
