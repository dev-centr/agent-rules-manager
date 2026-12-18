import { createEffect, createSignal } from "solid-js";
import { For, Match, Show, Switch } from "@solidjs/web";
import { applyHarnessRules, diffHarnessRules } from "~/api";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { refreshStatus, ruleMergeHarness, setNotice, setRuleMergeHarness } from "~/store";
import type { HarnessRulesApply, HarnessRulesDiff } from "~/types";

type MergeMode = "managed-block" | "append" | "replace";
type ViewTab = "edit" | "diff" | "before";

/** Non-destructive harness rule inspector, diff previewer, and backup-first merge editor. */
export default function HarnessRuleMergeModal() {
  const open = () => ruleMergeHarness() !== null;
  const harness = () => ruleMergeHarness() ?? "";

  const [loading, setLoading] = createSignal(false);
  const [saving, setSaving] = createSignal(false);
  const [mode, setMode] = createSignal<MergeMode>("managed-block");
  const [viewTab, setViewTab] = createSignal<ViewTab>("edit");
  const [diffData, setDiffData] = createSignal<HarnessRulesDiff | null>(null);
  const [editedContent, setEditedContent] = createSignal("");
  const [lastApply, setLastApply] = createSignal<HarnessRulesApply | null>(null);
  const [copied, setCopied] = createSignal(false);

  const loadDiff = async (nextMode: MergeMode = mode(), customBody = "") => {
    const h = harness();
    if (!h) return;
    setLoading(true);
    try {
      const res = await diffHarnessRules(h, nextMode, customBody);
      setDiffData(res);
      if (!customBody) setEditedContent(res.proposedContent);
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setLoading(false);
    }
  };

  createEffect(
    () => ruleMergeHarness(),
    (h) => {
      if (h) {
        setLastApply(null);
        setMode("managed-block");
        setViewTab("edit");
        void loadDiff("managed-block", "");
      } else {
        setDiffData(null);
        setEditedContent("");
      }
    },
  );

  const handleModeChange = (next: MergeMode) => {
    setMode(next);
    void loadDiff(next, "");
  };

  const handlePreviewCustomDiff = () => {
    void loadDiff(mode(), editedContent());
    setViewTab("diff");
  };

  const handleCopy = async () => {
    try {
      await navigator.clipboard.writeText(editedContent());
      setCopied(true);
      setTimeout(() => setCopied(false), 2000);
    } catch (e) {
      setNotice({ kind: "error", text: `Clipboard write failed: ${e instanceof Error ? e.message : String(e)}` });
    }
  };

  const handleSave = async () => {
    const h = harness();
    if (!h) return;
    setSaving(true);
    try {
      const ap = await applyHarnessRules(h, {
        mode: mode(),
        content: editedContent(),
        yes: true,
      });
      setLastApply(ap);
      if (ap.ok) {
        setNotice({
          kind: "ok",
          text: ap.backupPath
            ? `Saved & verified ${ap.targetPath} (backup: ${ap.backupPath})`
            : ap.message,
        });
        await loadDiff("managed-block", "");
        await refreshStatus();
      } else {
        setNotice({ kind: "error", text: ap.error || ap.message });
      }
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setSaving(false);
    }
  };

  const diffLines = () => (diffData()?.unifiedDiff || "").split("\n");

  return (
    <Dialog
      open={open()}
      onOpenChange={(isOpen) => {
        if (!isOpen) setRuleMergeHarness(null);
      }}
    >
      <DialogContent class="max-w-4xl">
        <DialogHeader>
          <DialogTitle class="capitalize">Harness Rules Inspector &amp; Merge — {harness()}</DialogTitle>
          <DialogDescription>
            Reads the existing on-disk harness configuration first, preserves custom rules outside managed markers, lets you edit the merge result, previews a unified diff, writes a backup before saving, and re-reads disk to verify.
          </DialogDescription>
        </DialogHeader>

        <Show
          when={!loading() || diffData()}
          fallback={<div class="arm-skel h-64 w-full" />}
        >
          <Show when={diffData()}>
            {(d) => (
              <div class="space-y-3">
                {/* Target & permissions bar */}
                <div class="flex flex-wrap items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-2 text-xs">
                  <div class="min-w-0 flex-1">
                    <div class="flex flex-wrap items-center gap-1.5">
                      <Badge variant={d().exists ? "info" : "subtle"}>
                        {d().exists ? "Exists on disk" : "New file"}
                      </Badge>
                      <Badge variant={d().readable ? "success" : "danger"}>
                        {d().readable ? "Readable" : "Unreadable"}
                      </Badge>
                      <Badge variant={d().writable ? "success" : "warning"}>
                        {d().writable ? "Writable" : "Read-only / Restricted"}
                      </Badge>
                      <Show when={d().hasUserCustomizations}>
                        <Badge variant="info">User customizations detected</Badge>
                      </Show>
                      <Show when={d().hasManagedBlock}>
                        <Badge variant="success">Managed block present</Badge>
                      </Show>
                    </div>
                    <div class="mt-1 break-all font-mono text-[11px] text-muted-foreground">
                      {d().targetPath || d().error}
                    </div>
                  </div>
                  <Button
                    variant="outline"
                    size="xs"
                    disabled={loading()}
                    onClick={() => void loadDiff(mode(), "")}
                  >
                    Re-read Disk (Before/After)
                  </Button>
                </div>

                <Show when={d().warnings.length > 0}>
                  <div class="rounded-md border border-status-push/40 bg-status-push/10 px-3 py-2 text-xs text-foreground">
                    <For each={d().warnings}>{(w) => <div>• {w}</div>}</For>
                  </div>
                </Show>

                <Show when={lastApply()?.verified}>
                  {(ap) => (
                    <div class="rounded-md border border-status-running/40 bg-status-running/10 px-3 py-2 text-xs text-status-running">
                      <div class="font-medium">Verified after-write readback OK (SHA {lastApply()!.afterSha256.slice(0, 12)})</div>
                      <Show when={lastApply()!.backupPath}>
                        <div class="mt-0.5 font-mono text-[11px]">Backup saved: {lastApply()!.backupPath}</div>
                      </Show>
                    </div>
                  )}
                </Show>

                {/* Merge mode + view tabs */}
                <div class="flex flex-wrap items-center justify-between gap-2">
                  <div class="flex flex-wrap items-center gap-1.5">
                    <span class="text-xs font-medium text-muted-foreground">Merge mode:</span>
                    <Button
                      variant={mode() === "managed-block" ? "default" : "outline"}
                      size="xs"
                      onClick={() => handleModeChange("managed-block")}
                    >
                      Managed Block (Safe)
                    </Button>
                    <Button
                      variant={mode() === "append" ? "default" : "outline"}
                      size="xs"
                      onClick={() => handleModeChange("append")}
                    >
                      Append
                    </Button>
                    <Button
                      variant={mode() === "replace" ? "destructive" : "outline"}
                      size="xs"
                      onClick={() => handleModeChange("replace")}
                    >
                      Replace All
                    </Button>
                  </div>

                  <div class="flex items-center gap-1">
                    <Button variant={viewTab() === "edit" ? "secondary" : "quiet"} size="xs" onClick={() => setViewTab("edit")}>
                      Edit Result
                    </Button>
                    <Button variant={viewTab() === "diff" ? "secondary" : "quiet"} size="xs" onClick={handlePreviewCustomDiff}>
                      Unified Diff
                    </Button>
                    <Button variant={viewTab() === "before" ? "secondary" : "quiet"} size="xs" onClick={() => setViewTab("before")}>
                      Before (On Disk)
                    </Button>
                  </div>
                </div>

                <Switch>
                  <Match when={viewTab() === "edit"}>
                    <textarea
                      value={editedContent()}
                      onInput={(e) => setEditedContent(e.currentTarget.value)}
                      spellcheck={false}
                      class="h-72 w-full rounded-md border border-border bg-terminal p-3 font-mono text-xs text-terminal-foreground focus:outline-none focus:ring-1 focus:ring-border-strong"
                    />
                  </Match>

                  <Match when={viewTab() === "before"}>
                    <pre class="h-72 overflow-auto whitespace-pre-wrap rounded-md border border-border-subtle bg-terminal p-3 font-mono text-xs text-terminal-foreground">
                      {d().beforeContent || "(file is currently empty or does not exist yet)"}
                    </pre>
                  </Match>

                  <Match when={viewTab() === "diff"}>
                    <div class="h-72 overflow-auto rounded-md border border-border-subtle bg-terminal p-3 font-mono text-[11px]">
                      <Show
                        when={d().unifiedDiff.trim().length > 0}
                        fallback={<span class="text-muted-foreground">No changes against on-disk file.</span>}
                      >
                        <For each={diffLines()}>
                          {(line) => (
                            <div
                              class={
                                line.startsWith("+") && !line.startsWith("+++")
                                  ? "bg-status-running/15 text-status-running"
                                  : line.startsWith("-") && !line.startsWith("---")
                                    ? "bg-status-error/15 text-status-error"
                                    : line.startsWith("@@")
                                      ? "text-link"
                                      : "text-terminal-foreground"
                              }
                            >
                              {line || " "}
                            </div>
                          )}
                        </For>
                      </Show>
                    </div>
                  </Match>
                </Switch>
              </div>
            )}
          </Show>
        </Show>

        <DialogFooter>
          <Button variant="outline" onClick={() => setRuleMergeHarness(null)}>
            Close
          </Button>
          <Button variant="outline" disabled={!editedContent()} onClick={() => void handleCopy()}>
            {copied() ? "Copied!" : "Copy Merged Text"}
          </Button>
          <Button
            disabled={
              saving() ||
              !diffData()?.writable ||
              editedContent() === (diffData()?.beforeContent ?? "")
            }
            onClick={() => void handleSave()}
          >
            {saving() ? "Saving & Verifying…" : "Save to Disk (with Backup)"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
