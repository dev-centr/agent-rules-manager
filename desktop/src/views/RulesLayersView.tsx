import { createSignal } from "solid-js";
import { For, Show } from "@solidjs/web";
import { open as openDialog } from "@tauri-apps/plugin-dialog";
import { openPath, readTextPreview, revealPath } from "~/api";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "~/components/ui/card";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "~/components/ui/tabs";
import { TextField, TextFieldInput } from "~/components/ui/text-field";
import {
  busyAction,
  layers,
  requestGuardedPullDialog,
  runFetchRemotes,
  runPushRepo,
  selectedRepoPath,
  selectProjectRepo,
  setNotice,
  status,
} from "~/store";
import type { RulePage } from "~/types";

function RulePageBranch(props: {
  page: RulePage;
  depth: number;
  selectedFile: string | null;
  onSelect: (path: string) => void;
}) {
  return (
    <div style={{ "padding-left": `${props.depth * 14}px` }}>
      <button
        type="button"
        onClick={() => props.onSelect(props.page.path)}
        class={`flex w-full items-center justify-between gap-2 rounded px-2 py-1 text-left text-xs transition-colors ${
          props.selectedFile === props.page.path
            ? "bg-surface-3 font-medium text-foreground"
            : "text-muted-foreground hover:bg-surface-2 hover:text-foreground"
        }`}
      >
        <span class="truncate font-mono">{props.page.label}</span>
      </button>
      <Show when={props.page.children.length > 0}>
        <div class="mt-0.5 space-y-0.5">
          <For each={props.page.children}>
            {(child) => (
              <RulePageBranch
                page={child}
                depth={props.depth + 1}
                selectedFile={props.selectedFile}
                onSelect={props.onSelect}
              />
            )}
          </For>
        </div>
      </Show>
    </div>
  );
}

export default function RulesLayersView() {
  const [repoInput, setRepoInput] = createSignal(selectedRepoPath());
  const [previewPath, setPreviewPath] = createSignal<string | null>(null);
  const [previewBody, setPreviewBody] = createSignal<string>("");
  const [previewLoading, setPreviewLoading] = createSignal(false);

  const inspectFile = async (path: string) => {
    setPreviewPath(path);
    setPreviewLoading(true);
    try {
      setPreviewBody(await readTextPreview(path));
    } catch (e) {
      setPreviewBody(`Could not read ${path}: ${e instanceof Error ? e.message : String(e)}`);
    } finally {
      setPreviewLoading(false);
    }
  };

  const pickProjectFolder = async () => {
    try {
      const picked = await openDialog({ directory: true, multiple: false, title: "Select project repository" });
      if (typeof picked === "string" && picked) {
        setRepoInput(picked);
        await selectProjectRepo(picked);
      }
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  return (
    <div class="mx-auto flex max-w-6xl flex-col gap-5">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="font-display text-2xl font-semibold tracking-tight">Rules &amp; 9-Layer Explorer</h1>
          <p class="mt-1 text-sm text-muted-foreground">
            Manage tracked agent-rules repositories with pre-pull security inspection and browse all 9 instruction layers.
          </p>
        </div>
        <Button variant="outline" size="sm" disabled={Boolean(busyAction())} onClick={() => void runFetchRemotes()}>
          Fetch All Remotes
        </Button>
      </header>

      <Tabs defaultValue="repos">
        <TabsList>
          <TabsTrigger value="repos">Repos &amp; Remote Guard</TabsTrigger>
          <TabsTrigger value="layers">9-Layer Explorer</TabsTrigger>
        </TabsList>

        <TabsContent value="repos" class="space-y-3 pt-2">
          <For each={status()?.repos ?? []}>
            {(repo) => (
              <Card>
                <CardContent class="flex flex-wrap items-center justify-between gap-4 pt-5">
                  <div class="min-w-0 flex-1 space-y-1">
                    <div class="flex flex-wrap items-center gap-2">
                      <span class="text-base font-semibold">{repo.name}</span>
                      <Badge variant="subtle">{repo.role}</Badge>
                      <Badge
                        variant={
                          repo.lastError
                            ? "danger"
                            : repo.behind > 0
                              ? "warning"
                              : repo.ahead > 0 || repo.dirty
                                ? "info"
                                : "success"
                        }
                      >
                        {repo.behind > 0
                          ? `${repo.behind} behind`
                          : repo.ahead > 0
                            ? `${repo.ahead} ahead`
                            : repo.dirty
                              ? `${repo.dirtyFiles.length} dirty`
                              : "synced"}
                      </Badge>
                    </div>
                    <div class="truncate font-mono text-xs text-muted-foreground">{repo.path}</div>
                    <div class="flex flex-wrap gap-4 font-mono text-xs text-muted-foreground">
                      <span>branch: {repo.branch}</span>
                      <span>local: {repo.head || "-"}</span>
                      <span>remote: {repo.remoteHead || "-"}</span>
                      <Show when={repo.lastFetchAt}>
                        <span>fetched: {repo.lastFetchAt}</span>
                      </Show>
                    </div>
                    <Show when={repo.lastError}>
                      <p class="text-xs text-status-error">{repo.lastError}</p>
                    </Show>
                  </div>

                  <div class="flex flex-wrap items-center gap-2">
                    <Button
                      variant="outline"
                      size="sm"
                      disabled={Boolean(busyAction())}
                      onClick={() => void runFetchRemotes(repo.name)}
                    >
                      Fetch
                    </Button>
                    <Button
                      variant={repo.behind > 0 ? "default" : "outline"}
                      size="sm"
                      disabled={Boolean(busyAction())}
                      onClick={() => void requestGuardedPullDialog(repo.name)}
                    >
                      Guard &amp; Pull
                    </Button>
                    <Button
                      variant={repo.ahead > 0 ? "default" : "outline"}
                      size="sm"
                      disabled={Boolean(busyAction()) || repo.ahead === 0}
                      onClick={() => void runPushRepo(repo.name)}
                    >
                      Push
                    </Button>
                    <Button variant="ghost" size="sm" onClick={() => void revealPath(repo.path)}>
                      Reveal
                    </Button>
                  </div>
                </CardContent>
              </Card>
            )}
          </For>
        </TabsContent>

        <TabsContent value="layers" class="space-y-4 pt-2">
          <Card>
            <CardContent class="flex flex-wrap items-end gap-3 pt-5">
              <TextField class="min-w-[18rem] flex-1" value={repoInput()} onChange={setRepoInput}>
                <TextFieldInput
                  placeholder="Optional project repo path (e.g. /path/to/repo)"
                  class="font-mono text-xs"
                />
              </TextField>
              <Button variant="outline" size="sm" onClick={() => void pickProjectFolder()}>
                Pick Folder…
              </Button>
              <Button size="sm" onClick={() => void selectProjectRepo(repoInput().trim())}>
                Inspect Layers
              </Button>
              <Show when={repoInput().trim()}>
                <Button
                  variant="ghost"
                  size="sm"
                  onClick={() => {
                    setRepoInput("");
                    void selectProjectRepo("");
                  }}
                >
                  Clear
                </Button>
              </Show>
            </CardContent>
          </Card>

          <div class="grid gap-4 lg:grid-cols-[22rem_minmax(0,1fr)]">
            <div class="space-y-2.5">
              <For each={layers()}>
                {(layer) => (
                  <Card>
                    <CardHeader class="pb-2">
                      <div class="flex items-center justify-between gap-2">
                        <CardTitle class="text-sm">{layer.title}</CardTitle>
                        <Badge variant={layer.present ? "success" : "subtle"}>
                          {layer.present ? `${layer.pages.length} item(s)` : "absent"}
                        </Badge>
                      </div>
                      <CardDescription class="text-xs">
                        {layer.place} — {layer.detail}
                      </CardDescription>
                    </CardHeader>
                    <Show when={layer.pages.length > 0}>
                      <CardContent class="max-h-56 overflow-y-auto pt-0">
                        <For each={layer.pages}>
                          {(page) => (
                            <RulePageBranch
                              page={page}
                              depth={0}
                              selectedFile={previewPath()}
                              onSelect={(p) => void inspectFile(p)}
                            />
                          )}
                        </For>
                      </CardContent>
                    </Show>
                  </Card>
                )}
              </For>
            </div>

            <Card class="h-fit">
              <CardHeader class="flex flex-row items-center justify-between gap-2 pb-2">
                <div class="min-w-0">
                  <CardTitle class="text-sm">Layer Document Preview</CardTitle>
                  <CardDescription class="truncate font-mono text-xs">
                    {previewPath() ?? "Select any file in the 9-layer tree to preview it."}
                  </CardDescription>
                </div>
                <Show when={previewPath()}>
                  {(p) => (
                    <div class="flex shrink-0 gap-1.5">
                      <Button variant="outline" size="xs" onClick={() => void openPath(p())}>
                        Open
                      </Button>
                      <Button variant="ghost" size="xs" onClick={() => void revealPath(p())}>
                        Reveal
                      </Button>
                    </div>
                  )}
                </Show>
              </CardHeader>
              <CardContent>
                <Show
                  when={!previewLoading()}
                  fallback={<div class="arm-skel h-64 w-full" />}
                >
                  <pre class="max-h-[34rem] overflow-auto rounded-md border border-border-subtle bg-terminal p-3 font-mono text-xs text-terminal-foreground">
                    {previewPath() ? previewBody() : "No document selected."}
                  </pre>
                </Show>
              </CardContent>
            </Card>
          </div>
        </TabsContent>
      </Tabs>
    </div>
  );
}
