import { createEffect, createSignal, onSettled } from "solid-js";
import { For, Show } from "@solidjs/web";
import {
  autostartStatus,
  installDevCentr,
  openInDevCentr,
  openPath,
  setAutostart,
  updateConfig,
} from "~/api";
import { UpdatesDiagnosticsBox } from "~/components/UpdatesDiagnosticsBox";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "~/components/ui/card";
import { Checkbox } from "~/components/ui/checkbox";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { devcentr, engineInfo, refreshStatus, setNotice, status } from "~/store";

export default function SettingsView() {
  const cfg = () => status()?.config;
  const info = () => engineInfo();

  const [autoPush, setAutoPush] = createSignal(false);
  const [syncIntervalSec, setSyncIntervalSec] = createSignal("300");
  const [fetchIntervalSec, setFetchIntervalSec] = createSignal("900");
  const [launchOnLogin, setLaunchOnLogin] = createSignal(false);
  const [saving, setSaving] = createSignal(false);

  createEffect(
    () => cfg(),
    (c) => {
      if (!c) return;
      setAutoPush(c.autoPush);
      setSyncIntervalSec(String(c.syncIntervalSec));
      setFetchIntervalSec(String(c.remoteFetchIntervalSec));
    },
  );

  onSettled(() => {
    void autostartStatus()
      .then(setLaunchOnLogin)
      .catch(() => {});
  });

  const handleSaveConfig = async () => {
    setSaving(true);
    try {
      await updateConfig({
        autoPush: autoPush(),
        syncIntervalSec: Number(syncIntervalSec()) || 300,
        remoteFetchIntervalSec: Number(fetchIntervalSec()) || 900,
      });
      await refreshStatus();
      setNotice({ kind: "ok", text: "Saved engine settings." });
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    } finally {
      setSaving(false);
    }
  };

  const handleToggleAutostart = async (checked: boolean) => {
    try {
      const next = await setAutostart(checked);
      setLaunchOnLogin(next);
      setNotice({ kind: "ok", text: next ? "Autostart enabled." : "Autostart disabled." });
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  const handleDevCentrAction = async () => {
    try {
      if (devcentr().installed) {
        await openInDevCentr("agent-rules-manager");
      } else {
        const res = await installDevCentr();
        setNotice({ kind: "ok", text: res.message });
      }
    } catch (e) {
      setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
    }
  };

  return (
    <div class="mx-auto flex max-w-5xl flex-col gap-6">
      <header>
        <h1 class="font-display text-2xl font-semibold tracking-tight">Settings &amp; Diagnostics</h1>
        <p class="mt-1 text-sm text-muted-foreground">
          Headless engine configuration, Vibrato integration, CLI-first agent access, updates, and built-in diagnostics.
        </p>
      </header>

      {/* Engine configuration & desktop behavior */}
      <div class="grid gap-4 lg:grid-cols-2">
        <Card>
          <CardHeader>
            <CardTitle class="text-base">Engine Configuration</CardTitle>
            <CardDescription class="font-mono text-xs">
              v{info()?.version ?? "-"} • PID {info()?.pid ?? "-"} • HTTP 127.0.0.1:{info()?.httpPort ?? 17355} • tgc={info()?.tgcRegion ? "on" : "off"}
            </CardDescription>
          </CardHeader>
          <CardContent class="space-y-4">
            <Checkbox checked={autoPush()} onChange={setAutoPush} label="Auto-push committed agent-rules repos on background timer" />

            <div class="grid gap-3 sm:grid-cols-2">
              <TextField value={syncIntervalSec()} onChange={setSyncIntervalSec}>
                <TextFieldLabel>Sync interval (seconds)</TextFieldLabel>
                <TextFieldInput class="font-mono" />
              </TextField>
              <TextField value={fetchIntervalSec()} onChange={setFetchIntervalSec}>
                <TextFieldLabel>Remote fetch interval (seconds)</TextFieldLabel>
                <TextFieldInput class="font-mono" />
              </TextField>
            </div>

            <div class="flex flex-wrap gap-2">
              <Button size="sm" disabled={saving()} onClick={() => void handleSaveConfig()}>
                {saving() ? "Saving…" : "Save Config"}
              </Button>
              <Show when={status()?.stateFilePath}>
                {(p) => (
                  <Button variant="outline" size="sm" onClick={() => void openPath(p())}>
                    Open state.kdl
                  </Button>
                )}
              </Show>
            </div>
          </CardContent>
        </Card>

        <Card>
          <CardHeader>
            <CardTitle class="text-base">Desktop &amp; Integration</CardTitle>
            <CardDescription>
              Beyond-MCP CLI-first architecture: coding agents invoke <code class="font-mono">agent-rules --json</code> and read{" "}
              <code class="font-mono">SKILL.md</code> rather than registering a local wrapper MCP server.
            </CardDescription>
          </CardHeader>
          <CardContent class="space-y-4">
            <Checkbox
              checked={launchOnLogin()}
              onChange={(c) => void handleToggleAutostart(c)}
              label="Launch Agent Rules Manager quietly in the background on Windows sign-in"
            />

            <div class="flex flex-wrap items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-2">
              <div>
                <div class="text-sm font-medium">DevCentr Vibrato</div>
                <div class="text-xs text-muted-foreground">
                  {devcentr().installed ? "Installed on this workstation" : "Not detected locally"}
                </div>
              </div>
              <Button variant="outline" size="sm" onClick={() => void handleDevCentrAction()}>
                {devcentr().installed ? "Open in Vibrato" : "Install Vibrato"}
              </Button>
            </div>

            <Show when={(status()?.prereqs.expectedMcps.length ?? 0) > 0}>
              <div>
                <div class="mb-1.5 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                  expected-mcps.kdl (Read-only inventory)
                </div>
                <div class="flex flex-wrap gap-1.5">
                  <For each={status()?.prereqs.expectedMcps ?? []}>
                    {(item) => (
                      <Badge variant="subtle" title={`${item.layer}: ${item.status}`}>
                        {item.name} ({item.layer})
                      </Badge>
                    )}
                  </For>
                </div>
              </div>
            </Show>
          </CardContent>
        </Card>
      </div>

      {/* Standardized 3-card Updates & Diagnostics layout */}
      <UpdatesDiagnosticsBox />
    </div>
  );
}
