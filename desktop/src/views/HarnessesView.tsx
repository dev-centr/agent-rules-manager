import { createEffect, createMemo, createSignal } from "solid-js";
import { For, Show } from "@solidjs/web";
import { openPath, readTextPreview, revealPath } from "~/api";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "~/components/ui/card";
import { busyAction, runHarnessSync, selectedHarness, setNotice, setRuleMergeHarness, setSelectedHarness, status } from "~/store";
import { cn } from "~/lib/utils";

function driftBadge(state: string) {
  if (state === "in-sync") return "success" as const;
  if (state === "behind") return "warning" as const;
  if (state === "ahead-or-diverged") return "danger" as const;
  return "subtle" as const;
}

export default function HarnessesView() {
  const harnesses = () => status()?.harnesses ?? [];
  const activeHarness = createMemo(
    () => harnesses().find((h) => h.name === selectedHarness()) ?? harnesses()[0] ?? null,
  );

  const [previewPath, setPreviewPath] = createSignal<string | null>(null);
  const [previewText, setPreviewText] = createSignal<string>("");
  const [previewLoading, setPreviewLoading] = createSignal(false);

  const loadPreview = async (path: string) => {
    setPreviewPath(path);
    setPreviewLoading(true);
    try {
      const txt = await readTextPreview(path);
      setPreviewText(txt);
    } catch (e) {
      setPreviewText(`Could not read ${path}: ${e instanceof Error ? e.message : String(e)}`);
    } finally {
      setPreviewLoading(false);
    }
  };

  createEffect(
    () => activeHarness()?.alwaysOnRulesPath ?? "",
    (path) => {
      if (path && activeHarness()?.alwaysOnRulesExists) {
        void loadPreview(path);
      } else {
        setPreviewPath(null);
        setPreviewText("");
      }
    },
  );

  const skillAuditForActive = createMemo(() => {
    const name = activeHarness()?.name;
    if (!name) return [];
    return (status()?.matrix ?? []).filter((m) => m.harness === name);
  });

  const handleAction = async (fn: () => Promise<void>) => {
    try {
      await fn();
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  return (
    <div class="mx-auto flex max-w-6xl flex-col gap-5">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="font-display text-2xl font-semibold tracking-tight">Harnesses &amp; Direct Rule Files</h1>
          <p class="mt-1 text-sm text-muted-foreground">
            Inspect per-harness rule surfaces, discovery roots, and stamp alignment recorded in harness.md.
          </p>
        </div>
        <Button size="sm" disabled={Boolean(busyAction())} onClick={() => void runHarnessSync({ all: true })}>
          Sync All Harnesses
        </Button>
      </header>

      <div class="grid gap-4 lg:grid-cols-[17rem_minmax(0,1fr)]">
        {/* Left selector list */}
        <Card class="h-fit">
          <CardHeader class="pb-2">
            <CardTitle class="text-sm">Registered Harnesses</CardTitle>
          </CardHeader>
          <CardContent class="flex flex-col gap-1.5">
            <For each={harnesses()}>
              {(h) => (
                <button
                  type="button"
                  onClick={() => setSelectedHarness(h.name)}
                  class={cn(
                    "flex flex-col gap-1 rounded-md border px-3 py-2 text-left transition-colors",
                    activeHarness()?.name === h.name
                      ? "border-border-strong bg-surface-2"
                      : "border-border-subtle bg-surface-0 hover:bg-surface-2",
                  )}
                >
                  <div class="flex items-center justify-between gap-2">
                    <span class="text-sm font-medium capitalize">{h.name}</span>
                    <Badge variant={driftBadge(h.driftState)}>{h.driftState}</Badge>
                  </div>
                  <div class="flex items-center justify-between text-[11px] text-muted-foreground">
                    <span class="font-mono">{h.syncedSha ? h.syncedSha.slice(0, 8) : "no stamp"}</span>
                    <Show when={h.commitsBehind > 0}>
                      <span class="text-status-push">+{h.commitsBehind} behind</span>
                    </Show>
                  </div>
                </button>
              )}
            </For>
          </CardContent>
        </Card>

        {/* Right detail pane */}
        <Show when={activeHarness()} fallback={<Card><CardContent class="py-8 text-sm text-muted-foreground">Select a harness.</CardContent></Card>}>
          {(h) => (
            <div class="flex min-w-0 flex-col gap-4">
              <Card>
                <CardHeader class="flex flex-row flex-wrap items-start justify-between gap-3">
                  <div>
                    <div class="flex flex-wrap items-center gap-2">
                      <CardTitle class="capitalize">{h().name}</CardTitle>
                      <Badge variant={driftBadge(h().driftState)}>{h().driftState}</Badge>
                      <Show when={h().isPrimaryBlock}>
                        <Badge variant="info">Primary config block</Badge>
                      </Show>
                    </div>
                    <CardDescription class="mt-1 font-mono text-xs">
                      SHA: {h().syncedSha || "(unstamped)"} • Label: {h().syncedLabel || "-"} • Synced: {h().syncedAt || "-"}
                    </CardDescription>
                  </div>
                  <div class="flex flex-wrap gap-2">
                    <Button
                      variant="secondary"
                      size="sm"
                      onClick={() => setRuleMergeHarness(h().name)}
                    >
                      Inspect / Merge Rules…
                    </Button>
                    <Button
                      size="sm"
                      disabled={Boolean(busyAction())}
                      onClick={() => void runHarnessSync({ harness: h().name })}
                    >
                      Sync Harness
                    </Button>
                    <Button
                      variant="outline"
                      size="sm"
                      disabled={Boolean(busyAction())}
                      onClick={() => void runHarnessSync({ harness: h().name, force: true })}
                    >
                      Force Resync
                    </Button>
                  </div>
                </CardHeader>
                <CardContent class="grid gap-3 sm:grid-cols-2">
                  <div class="rounded-md border border-border-subtle bg-surface-0 p-3">
                    <div class="flex items-center justify-between gap-2 text-xs font-semibold">
                      <span>ALWAYS_ON_RULES</span>
                      <Badge variant={h().alwaysOnRulesExists ? "success" : "danger"}>
                        {h().alwaysOnRulesExists ? "Present" : "Missing"}
                      </Badge>
                    </div>
                    <p class="mt-1 break-all font-mono text-[11px] text-muted-foreground">
                      {h().alwaysOnRulesPath || h().alwaysOnRulesRaw || "(unset)"}
                    </p>
                    <div class="mt-2 flex flex-wrap gap-1.5">
                      <Button
                        variant="secondary"
                        size="xs"
                        onClick={() => setRuleMergeHarness(h().name)}
                      >
                        Inspect / Diff / Merge…
                      </Button>
                      <Button
                        variant="outline"
                        size="xs"
                        disabled={!h().alwaysOnRulesExists}
                        onClick={() => void loadPreview(h().alwaysOnRulesPath)}
                      >
                        Preview
                      </Button>
                      <Button
                        variant="outline"
                        size="xs"
                        disabled={!h().alwaysOnRulesExists}
                        onClick={() => void handleAction(() => openPath(h().alwaysOnRulesPath))}
                      >
                        Open
                      </Button>
                      <Button
                        variant="ghost"
                        size="xs"
                        disabled={!h().alwaysOnRulesExists}
                        onClick={() => void handleAction(() => revealPath(h().alwaysOnRulesPath))}
                      >
                        Reveal
                      </Button>
                    </div>
                  </div>

                  <div class="rounded-md border border-border-subtle bg-surface-0 p-3">
                    <div class="flex items-center justify-between gap-2 text-xs font-semibold">
                      <span>SKILLS_DISCOVERY_ROOT</span>
                      <Badge variant={h().skillsDiscoveryRootExists ? "success" : "danger"}>
                        {h().skillsDiscoveryRootExists ? "Present" : "Missing"}
                      </Badge>
                    </div>
                    <p class="mt-1 break-all font-mono text-[11px] text-muted-foreground">
                      {h().skillsDiscoveryRoot || h().skillsDiscoveryRootRaw || "(unset)"}
                    </p>
                    <div class="mt-2 flex flex-wrap gap-1.5">
                      <Button
                        variant="outline"
                        size="xs"
                        disabled={!h().skillsDiscoveryRootExists}
                        onClick={() => void handleAction(() => openPath(h().skillsDiscoveryRoot))}
                      >
                        Open Folder
                      </Button>
                      <Show when={status()?.config.harnessMdPath}>
                        {(md) => (
                          <Button variant="ghost" size="xs" onClick={() => void loadPreview(md())}>
                            Preview harness.md
                          </Button>
                        )}
                      </Show>
                    </div>
                  </div>

                  <div class="rounded-md border border-border-subtle bg-surface-0 p-3 sm:col-span-2">
                    <div class="flex items-center justify-between gap-2 text-xs font-semibold">
                      <span>LOCAL_RULES_DIR &amp; Discovered Files</span>
                      <Badge variant={h().localRulesDirExists ? "success" : "subtle"}>
                        {h().ruleFiles.length} file(s)
                      </Badge>
                    </div>
                    <p class="mt-1 break-all font-mono text-[11px] text-muted-foreground">
                      {h().localRulesDir || h().localRulesDirRaw || "(not configured)"}
                    </p>
                    <Show when={h().ruleFiles.length > 0}>
                      <div class="mt-2 flex flex-col gap-1.5">
                        <For each={h().ruleFiles}>
                          {(rf) => (
                            <div class="flex flex-wrap items-center justify-between gap-2 rounded border border-border-subtle bg-surface-1 px-2.5 py-1.5">
                              <div class="min-w-0 flex-1">
                                <div class="flex items-center gap-2 text-xs">
                                  <span class="font-medium">{rf.name}</span>
                                  <Badge variant="subtle">{rf.kind}</Badge>
                                </div>
                                <div class="truncate font-mono text-[11px] text-muted-foreground">{rf.path}</div>
                              </div>
                              <div class="flex shrink-0 gap-1">
                                <Button variant="outline" size="xs" onClick={() => void loadPreview(rf.path)}>
                                  Preview
                                </Button>
                                <Button
                                  variant="outline"
                                  size="xs"
                                  onClick={() => void handleAction(() => openPath(rf.path))}
                                >
                                  Open
                                </Button>
                                <Button
                                  variant="ghost"
                                  size="xs"
                                  onClick={() => void handleAction(() => revealPath(rf.path))}
                                >
                                  Reveal
                                </Button>
                              </div>
                            </div>
                          )}
                        </For>
                      </div>
                    </Show>
                  </div>
                </CardContent>
              </Card>

              <Show when={h().skillsExcluded.length > 0 || skillAuditForActive().length > 0}>
                <Card>
                  <CardHeader class="pb-2">
                    <CardTitle class="text-sm">Harness Skill Coverage</CardTitle>
                    <CardDescription>
                      {h().skillsExcluded.length > 0
                        ? `Excluded: ${h().skillsExcluded.join(", ")}`
                        : "All non-excluded skills checked against skillsDiscoveryRoot."}
                    </CardDescription>
                  </CardHeader>
                  <CardContent class="flex flex-wrap gap-1.5">
                    <For each={skillAuditForActive()}>
                      {(item) => (
                        <Badge
                          variant={
                            item.state === "linked"
                              ? "success"
                              : item.state === "copied" || item.state === "personal-local"
                                ? "info"
                                : item.state === "excluded" || item.state === "deprecated"
                                  ? "subtle"
                                  : "danger"
                          }
                          title={`${item.skill}: ${item.state}`}
                        >
                          {item.skill}: {item.state}
                        </Badge>
                      )}
                    </For>
                  </CardContent>
                </Card>
              </Show>

              <Show when={previewPath()}>
                <Card>
                  <CardHeader class="flex flex-row items-center justify-between gap-2 pb-2">
                    <div class="min-w-0">
                      <CardTitle class="text-sm">File Preview</CardTitle>
                      <CardDescription class="truncate font-mono text-xs">{previewPath()}</CardDescription>
                    </div>
                    <Button
                      variant="outline"
                      size="xs"
                      onClick={() => previewPath() && void handleAction(() => openPath(previewPath()!))}
                    >
                      Open in Editor
                    </Button>
                  </CardHeader>
                  <CardContent>
                    <Show
                      when={!previewLoading()}
                      fallback={<div class="arm-skel h-40 w-full" />}
                    >
                      <pre class="max-h-96 overflow-auto rounded-md border border-border-subtle bg-terminal p-3 font-mono text-xs text-terminal-foreground">
                        {previewText()}
                      </pre>
                    </Show>
                  </CardContent>
                </Card>
              </Show>
            </div>
          )}
        </Show>
      </div>
    </div>
  );
}
