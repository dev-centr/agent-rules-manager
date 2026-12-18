import { createEffect, createSignal } from "solid-js";
import { For, Match, Show, Switch } from "@solidjs/web";
import { open as openDialog } from "@tauri-apps/plugin-dialog";
import {
  fetchBootstrap,
  fetchInstallPrompt,
  fetchMountStatus,
  generateBootstrap,
  mountWorkspace,
  openPath,
  unmountWorkspace,
} from "~/api";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { engineInfo, installModalOpen, setInstallModalOpen, setNotice, status } from "~/store";
import type { BootstrapResult, MountResult } from "~/types";

type TabId = "prompt" | "mount" | "aggregator";

/** Modal providing universal agent seed instructions, sandboxed workspace mount controls, and CLI/UTCP/MCP endpoints. */
export default function InstallAgentModal() {
  const [tab, setTab] = createSignal<TabId>("prompt");
  const [workspaceInput, setWorkspaceInput] = createSignal("");
  const [orgInput, setOrgInput] = createSignal("");
  const [promptText, setPromptText] = createSignal("");
  const [bootstrapInfo, setBootstrapInfo] = createSignal<BootstrapResult | null>(null);
  const [loadingPrompt, setLoadingPrompt] = createSignal(false);
  const [copiedKey, setCopiedKey] = createSignal<string | null>(null);

  const [useCopy, setUseCopy] = createSignal(false);
  const [localExclude, setLocalExclude] = createSignal(false);
  const [mountResult, setMountResult] = createSignal<MountResult | null>(null);
  const [mountBusy, setMountBusy] = createSignal(false);

  const port = () => engineInfo()?.httpPort || status()?.config.ipcPort || 17355;

  const copyText = async (key: string, value: string) => {
    try {
      await navigator.clipboard.writeText(value);
      setCopiedKey(key);
      setTimeout(() => {
        if (copiedKey() === key) setCopiedKey(null);
      }, 2200);
    } catch (e) {
      setNotice({ kind: "error", text: `Clipboard write failed: ${e instanceof Error ? e.message : String(e)}` });
    }
  };

  const loadPromptAndBootstrap = async () => {
    setLoadingPrompt(true);
    try {
      const [pRes, bRes] = await Promise.all([
        fetchInstallPrompt(workspaceInput().trim()),
        fetchBootstrap(),
      ]);
      setPromptText(pRes.prompt);
      setBootstrapInfo(bRes);
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setLoadingPrompt(false);
    }
  };

  const refreshBootstrapFile = async () => {
    setLoadingPrompt(true);
    try {
      const bRes = await generateBootstrap();
      setBootstrapInfo(bRes);
      const pRes = await fetchInstallPrompt(workspaceInput().trim());
      setPromptText(pRes.prompt);
      setNotice({ kind: "ok", text: `Generated ${bRes.outputPath}` });
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setLoadingPrompt(false);
    }
  };

  const checkMount = async (ws = workspaceInput().trim()) => {
    if (!ws) return;
    setMountBusy(true);
    try {
      const st = await fetchMountStatus(ws);
      setMountResult(st);
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setMountBusy(false);
    }
  };

  const browseWorkspace = async () => {
    try {
      const selected = await openDialog({ directory: true, multiple: false, title: "Select workspace repository" });
      if (typeof selected === "string" && selected.length > 0) {
        setWorkspaceInput(selected);
        void checkMount(selected);
      }
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  const handleMount = async () => {
    const ws = workspaceInput().trim();
    if (!ws) {
      setNotice({ kind: "error", text: "Enter or select a workspace folder first." });
      return;
    }
    setMountBusy(true);
    try {
      const res = await mountWorkspace({
        workspace: ws,
        org: orgInput().trim(),
        copy: useCopy(),
        localExclude: localExclude(),
      });
      setMountResult(res);
      setNotice({
        kind: res.ok ? "ok" : "error",
        text: res.ok
          ? `Mounted .agent-rules/ into ${res.workspace} (${res.mode}, gitignore: ${res.gitignoreAction})`
          : res.errors.join("; "),
      });
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setMountBusy(false);
    }
  };

  const handleUnmount = async () => {
    const ws = workspaceInput().trim();
    if (!ws) return;
    setMountBusy(true);
    try {
      const res = await unmountWorkspace(ws);
      setMountResult(res);
      setNotice({
        kind: res.ok ? "ok" : "error",
        text: res.ok ? `Safely unmounted ${res.mountDir}` : res.errors.join("; "),
      });
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setMountBusy(false);
    }
  };

  createEffect(
    () => installModalOpen(),
    (isOpen) => {
      if (isOpen) {
        if (!workspaceInput() && status()?.config.codeRoot) {
          setWorkspaceInput(`${status()!.config.codeRoot}\\github.com\\dev-centr\\agent-rules-manager`);
        }
        void loadPromptAndBootstrap();
      }
    },
  );

  return (
    <Dialog open={installModalOpen()} onOpenChange={(open) => setInstallModalOpen(open)}>
      <DialogContent class="max-w-4xl">
        <DialogHeader>
          <DialogTitle>Install / Seed Any AI Agent or Harness</DialogTitle>
          <DialogDescription>
            Paste the universal seed prompt into a new agent or sandboxed session. It discovers all 9 layers, adapts to sandbox permissions (Direct / Virtual Mount / Aggregator), extrapolates native rule filenames, and protects existing user customizations.
          </DialogDescription>
        </DialogHeader>

        <div class="flex flex-wrap gap-1.5 border-b border-border pb-2">
          <Button variant={tab() === "prompt" ? "default" : "quiet"} size="xs" onClick={() => setTab("prompt")}>
            Universal Seed Prompt
          </Button>
          <Button
            variant={tab() === "mount" ? "default" : "quiet"}
            size="xs"
            onClick={() => {
              setTab("mount");
              void checkMount();
            }}
          >
            Workspace Mount (Sandboxed)
          </Button>
          <Button variant={tab() === "aggregator" ? "default" : "quiet"} size="xs" onClick={() => setTab("aggregator")}>
            Aggregator (CLI / UTCP / MCP)
          </Button>
        </div>

        <Switch>
          <Match when={tab() === "prompt"}>
            <div class="space-y-3">
              <div class="flex flex-wrap items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-2 text-xs">
                <div class="min-w-0 flex-1">
                  <span class="font-medium">Host bootstrap index: </span>
                  <span class="font-mono text-muted-foreground">
                    {bootstrapInfo()?.outputPath || `${status()?.config.codeRoot ?? ""}\\AGENT-BOOTSTRAP.md`}
                  </span>
                </div>
                <div class="flex shrink-0 items-center gap-1.5">
                  <Button
                    variant="outline"
                    size="xs"
                    disabled={loadingPrompt()}
                    onClick={() => void refreshBootstrapFile()}
                  >
                    Regenerate AGENT-BOOTSTRAP.md
                  </Button>
                  <Show when={bootstrapInfo()?.outputPath}>
                    {(p) => (
                      <Button variant="ghost" size="xs" onClick={() => void openPath(p())}>
                        Open
                      </Button>
                    )}
                  </Show>
                </div>
              </div>

              <div class="flex flex-wrap items-center gap-2">
                <input
                  type="text"
                  value={workspaceInput()}
                  onInput={(e) => setWorkspaceInput(e.currentTarget.value)}
                  placeholder="Optional target workspace path for Mode 2 snippet…"
                  class="min-w-[260px] flex-1 rounded-md border border-border bg-surface-0 px-2.5 py-1.5 font-mono text-xs text-foreground"
                />
                <Button variant="outline" size="xs" onClick={() => void loadPromptAndBootstrap()}>
                  Update Prompt
                </Button>
                <Button
                  size="sm"
                  disabled={!promptText()}
                  onClick={() => void copyText("seed", promptText())}
                >
                  {copiedKey() === "seed" ? "Copied!" : "Copy Seed Prompt"}
                </Button>
              </div>

              <Show
                when={!loadingPrompt()}
                fallback={<div class="arm-skel h-56 w-full" />}
              >
                <pre class="max-h-72 overflow-auto whitespace-pre-wrap rounded-md border border-border-subtle bg-terminal p-3 font-mono text-xs text-terminal-foreground">
                  {promptText()}
                </pre>
              </Show>

              <div class="grid gap-2 sm:grid-cols-2">
                <div class="rounded-md border border-border-subtle bg-surface-0 p-2.5 text-xs">
                  <div class="font-semibold">Filename Extrapolation Built-In</div>
                  <p class="mt-1 text-muted-foreground">
                    Instructs agents to map rules natively (<code>AGENTS.md</code> for OpenCode/Codex, <code>CLAUDE.md</code>, <code>GEMINI.md</code>, <code>.cursor/rules/*.mdc</code>) instead of missing rules when a harness rejects <code>RULES.md</code>.
                  </p>
                </div>
                <div class="rounded-md border border-border-subtle bg-surface-0 p-2.5 text-xs">
                  <div class="font-semibold">Incompatibility Rejection Gate</div>
                  <p class="mt-1 text-muted-foreground">
                    Requires agents to halt with <code>AGENT-RULES-INCOMPATIBLE</code> if a harness cannot persist rules or reach any of Modes 1–3, avoiding silent rule drift.
                  </p>
                </div>
              </div>
            </div>
          </Match>

          <Match when={tab() === "mount"}>
            <div class="space-y-3">
              <div class="flex flex-wrap items-center gap-2">
                <input
                  type="text"
                  value={workspaceInput()}
                  onInput={(e) => setWorkspaceInput(e.currentTarget.value)}
                  placeholder="Workspace repository folder…"
                  class="min-w-[260px] flex-1 rounded-md border border-border bg-surface-0 px-2.5 py-1.5 font-mono text-xs text-foreground"
                />
                <Button variant="outline" size="xs" onClick={() => void browseWorkspace()}>
                  Browse…
                </Button>
                <input
                  type="text"
                  value={orgInput()}
                  onInput={(e) => setOrgInput(e.currentTarget.value)}
                  placeholder="Org override (optional)"
                  class="w-40 rounded-md border border-border bg-surface-0 px-2.5 py-1.5 font-mono text-xs text-foreground"
                />
              </div>

              <div class="flex flex-wrap items-center gap-4 text-xs">
                <label class="flex items-center gap-1.5">
                  <input
                    type="checkbox"
                    checked={useCopy()}
                    onChange={(e) => setUseCopy(e.currentTarget.checked)}
                  />
                  <span>Copy files instead of junction/symlink (<code>--copy</code>)</span>
                </label>
                <label class="flex items-center gap-1.5">
                  <input
                    type="checkbox"
                    checked={localExclude()}
                    onChange={(e) => setLocalExclude(e.currentTarget.checked)}
                  />
                  <span>Use <code>.git/info/exclude</code> instead of <code>.gitignore</code></span>
                </label>
              </div>

              <div class="flex flex-wrap items-center gap-2">
                <Button size="sm" disabled={mountBusy()} onClick={() => void handleMount()}>
                  Mount .agent-rules
                </Button>
                <Button variant="outline" size="sm" disabled={mountBusy()} onClick={() => void checkMount()}>
                  Check Status
                </Button>
                <Button
                  variant="destructive"
                  size="sm"
                  disabled={mountBusy() || !mountResult()?.mounted}
                  onClick={() => void handleUnmount()}
                >
                  Unmount Safely
                </Button>
              </div>

              <Show when={mountResult()}>
                {(mr) => (
                  <div class="space-y-2 rounded-md border border-border-subtle bg-surface-0 p-3 text-xs">
                    <div class="flex flex-wrap items-center gap-2">
                      <Badge variant={mr().mounted ? "success" : "subtle"}>
                        {mr().mounted ? `Mounted (${mr().mode || "junction"})` : "Not Mounted"}
                      </Badge>
                      <Show when={mr().mounted}>
                        <Badge variant={mr().ignoredByGit ? "success" : "warning"}>
                          {mr().ignoredByGit ? `Gitignored (${mr().gitignoreAction})` : `Check gitignore (${mr().gitignoreAction})`}
                        </Badge>
                      </Show>
                    </div>
                    <Show when={mr().entries.length > 0}>
                      <div class="space-y-1 font-mono text-[11px]">
                        <For each={mr().entries}>
                          {(e) => (
                            <div class="flex items-center justify-between gap-2 rounded bg-surface-1 px-2 py-1">
                              <span class="font-semibold text-foreground">{e.slot}</span>
                              <span class="truncate text-muted-foreground">{e.mode} -&gt; {e.targetPath}</span>
                              <Badge variant={e.ok ? "success" : "danger"}>{e.ok ? "ok" : "err"}</Badge>
                            </div>
                          )}
                        </For>
                      </div>
                    </Show>
                  </div>
                )}
              </Show>
            </div>
          </Match>

          <Match when={tab() === "aggregator"}>
            <div class="space-y-3 text-xs">
              <div class="rounded-md border border-border-subtle bg-surface-0 p-3">
                <div class="flex items-center justify-between">
                  <span class="font-semibold">1. Shell-Capable CLI Aggregator (Preferred, Zero Daemon Required)</span>
                  <Button
                    variant="outline"
                    size="xs"
                    onClick={() => void copyText("cli", "agent-rules bundle -json\nagent-rules read canonical/user.md -json")}
                  >
                    {copiedKey() === "cli" ? "Copied!" : "Copy"}
                  </Button>
                </div>
                <pre class="mt-2 rounded bg-terminal p-2.5 font-mono text-[11px] text-terminal-foreground">
                  {`agent-rules bootstrap\nagent-rules bundle --workspace . -json\nagent-rules read canonical/user.md -json\nagent-rules harnesses inspect <id> -json`}
                </pre>
              </div>

              <div class="rounded-md border border-border-subtle bg-surface-0 p-3">
                <div class="flex items-center justify-between">
                  <span class="font-semibold">2. UTCP Discovery Manual (Loopback HTTP)</span>
                  <Button
                    variant="outline"
                    size="xs"
                    onClick={() => void copyText("utcp", `http://127.0.0.1:${port()}/v1/utcp.json`)}
                  >
                    {copiedKey() === "utcp" ? "Copied!" : "Copy URL"}
                  </Button>
                </div>
                <p class="mt-1 font-mono text-[11px] text-muted-foreground">
                  GET http://127.0.0.1:{port()}/v1/utcp.json
                </p>
              </div>

              <div class="rounded-md border border-border-subtle bg-surface-0 p-3">
                <div class="flex items-center justify-between">
                  <span class="font-semibold">3. Stateless Streamable HTTP MCP (2026-07-28, Shell-less Clients Only)</span>
                  <Button
                    variant="outline"
                    size="xs"
                    onClick={() => void copyText("mcp", `http://127.0.0.1:${port()}/v1/mcp`)}
                  >
                    {copiedKey() === "mcp" ? "Copied!" : "Copy URL"}
                  </Button>
                </div>
                <p class="mt-1 font-mono text-[11px] text-muted-foreground">
                  POST http://127.0.0.1:{port()}/v1/mcp (read-only tools) • stdio fallback: <code>agent-rules mcp</code>
                </p>
              </div>
            </div>
          </Match>
        </Switch>

        <DialogFooter>
          <Button variant="outline" onClick={() => setInstallModalOpen(false)}>
            Close
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
