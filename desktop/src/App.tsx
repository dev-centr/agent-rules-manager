import { createEffect, createSignal, onCleanup, onSettled } from "solid-js";
import { For, Match, Show, Switch } from "@solidjs/web";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import GuardModal from "~/components/GuardModal";
import HarnessRuleMergeModal from "~/components/HarnessRuleMergeModal";
import InstallAgentModal from "~/components/InstallAgentModal";
import ThemePage from "~/components/ThemePage";
import ThemeToggle from "~/components/ThemeToggle";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { registerAgentTools } from "~/lib/agent-tools";
import { initTheme } from "~/lib/theme";
import { cn } from "~/lib/utils";
import { applyZoom, resetZoom, zoom, zoomIn, zoomOut } from "~/lib/zoom";
import {
  activeView,
  bootstrapApp,
  busyAction,
  canGoBack,
  canGoForward,
  connected,
  goBack,
  goForward,
  navigate,
  notice,
  refreshStatus,
  setConnected,
  setInstallModalOpen,
  setNotice,
  status,
} from "~/store";
import type { ViewId } from "~/types";
import HarnessesView from "~/views/HarnessesView";
import OverviewView from "~/views/OverviewView";
import RulesLayersView from "~/views/RulesLayersView";
import SettingsView from "~/views/SettingsView";
import SkillsView from "~/views/SkillsView";
import WorkspaceView from "~/views/WorkspaceView";

const NAV_ITEMS: Array<{ id: ViewId; label: string }> = [
  { id: "overview", label: "Overview" },
  { id: "harnesses", label: "Harnesses" },
  { id: "rules", label: "Rules & Layers" },
  { id: "skills", label: "Skills" },
  { id: "workspace", label: "Workspace" },
  { id: "themes", label: "Themes" },
  { id: "settings", label: "Settings" },
];

export default function App() {
  const win = getCurrentWindow();
  const [maximized, setMaximized] = createSignal(false);
  const driftCount = () =>
    (status()?.harnesses ?? []).filter((h) => h.driftState !== "in-sync").length +
    (status()?.repos ?? []).filter((r) => r.behind > 0 || r.ahead > 0).length;

  onSettled(() => {
    initTheme();
    applyZoom(zoom());
    registerAgentTools();
    void bootstrapApp();
    void win.isMaximized().then(setMaximized).catch(() => {});

    let timer: ReturnType<typeof setTimeout> | undefined;
    const scheduleRefresh = () => {
      if (timer) clearTimeout(timer);
      timer = setTimeout(() => void refreshStatus(), 250);
    };

    const unlisteners: Array<() => void> = [];
    void win.onResized(() => {
      void win.isMaximized().then(setMaximized).catch(() => {});
    }).then((u) => unlisteners.push(u));
    void listen("agent-rules://event", scheduleRefresh).then((u) => unlisteners.push(u));
    void listen<{ connected?: boolean }>("agent-rules://connection", (ev) => {
      setConnected(Boolean(ev.payload?.connected));
      if (ev.payload?.connected) scheduleRefresh();
    }).then((u) => unlisteners.push(u));

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.ctrlKey && (e.key === "=" || e.key === "+")) {
        e.preventDefault();
        zoomIn();
      } else if (e.ctrlKey && e.key === "-") {
        e.preventDefault();
        zoomOut();
      } else if (e.ctrlKey && e.key === "0") {
        e.preventDefault();
        resetZoom();
      } else if (e.altKey && e.key === "ArrowLeft") {
        e.preventDefault();
        goBack();
      } else if (e.altKey && e.key === "ArrowRight") {
        e.preventDefault();
        goForward();
      }
    };
    window.addEventListener("keydown", onKeyDown);

    onCleanup(() => {
      if (timer) clearTimeout(timer);
      window.removeEventListener("keydown", onKeyDown);
      for (const unlisten of unlisteners) unlisten();
    });
  });

  createEffect(
    () => notice(),
    (cur) => {
      if (!cur || cur.kind === "error") return;
      const t = setTimeout(() => setNotice(null), 5000);
      return () => clearTimeout(t);
    },
  );

  return (
    <div class="flex h-screen w-screen flex-col overflow-hidden bg-background text-foreground">
      {/* Custom frameless titlebar */}
      <header
        data-tauri-drag-region
        class="flex h-11 shrink-0 select-none items-center justify-between border-b border-border bg-toolbar-1 px-3"
      >
        <div class="flex items-center gap-2" data-tauri-drag-region>
          <img src="/agent-rules-manager-glyph.svg" alt="" class="size-5 shrink-0" />
          <span class="font-display text-sm font-semibold tracking-tight" data-tauri-drag-region>
            Agent Rules Manager
          </span>
          <div class="ml-2 flex items-center gap-0.5">
            <Button
              variant="quiet"
              size="xs"
              class="h-7 w-7 p-0"
              disabled={!canGoBack()}
              onClick={goBack}
              aria-label="Back"
              title="Back (Alt+Left)"
            >
              <svg viewBox="0 0 16 16" class="size-3.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                <path d="M10 3.5L5.5 8 10 12.5" />
              </svg>
            </Button>
            <Button
              variant="quiet"
              size="xs"
              class="h-7 w-7 p-0"
              disabled={!canGoForward()}
              onClick={goForward}
              aria-label="Forward"
              title="Forward (Alt+Right)"
            >
              <svg viewBox="0 0 16 16" class="size-3.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                <path d="M6 3.5L10.5 8 6 12.5" />
              </svg>
            </Button>
          </div>
        </div>

        <div class="flex items-center gap-1">
          <Show when={busyAction()}>
            {(msg) => (
              <span class="mr-2 text-xs text-muted-foreground">{msg()}</span>
            )}
          </Show>
          <Button
            variant="outline"
            size="xs"
            class="mr-1 h-7 whitespace-nowrap px-2 text-xs"
            onClick={() => setInstallModalOpen(true)}
            title="Copy universal seed prompt or configure sandboxed workspace mount"
          >
            Bootstrap an Agent
          </Button>
          <ThemeToggle />
          <Button
            variant="quiet"
            size="xs"
            class="h-7 w-7 p-0"
            aria-label="Minimize"
            title="Minimize"
            onClick={() => void win.minimize()}
          >
            <svg viewBox="0 0 16 16" class="size-3.5" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" aria-hidden="true">
              <path d="M3.5 8.5h9" />
            </svg>
          </Button>
          <Button
            variant="quiet"
            size="xs"
            class="h-7 w-7 p-0"
            aria-label={maximized() ? "Restore" : "Maximize"}
            title={maximized() ? "Restore" : "Maximize"}
            onClick={() => void win.toggleMaximize()}
          >
            <Show
              when={maximized()}
              fallback={
                <svg viewBox="0 0 16 16" class="size-3.5" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" aria-hidden="true">
                  <rect x="3.5" y="3.5" width="9" height="9" rx="1" />
                </svg>
              }
            >
              <svg viewBox="0 0 16 16" class="size-3.5" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" aria-hidden="true">
                <path d="M5.5 3.5h6a1 1 0 0 1 1 1v6" />
                <rect x="3.5" y="5.5" width="7" height="7" rx="1" />
              </svg>
            </Show>
          </Button>
          <Button
            variant="quiet"
            size="xs"
            class="h-7 w-7 p-0 hover:bg-status-error/15 hover:text-status-error"
            aria-label="Close"
            title="Close"
            onClick={() => void win.close()}
          >
            <svg viewBox="0 0 16 16" class="size-3.5" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" aria-hidden="true">
              <path d="M4 4l8 8M12 4l-8 8" />
            </svg>
          </Button>
        </div>
      </header>

      {/* Main layout: rail + workspace */}
      <div class="flex min-h-0 flex-1 overflow-hidden">
        <aside class="flex w-52 shrink-0 flex-col justify-between border-r border-border bg-surface-1 p-2.5">
          <nav class="flex flex-col gap-1" aria-label="Main navigation">
            <For each={NAV_ITEMS}>
              {(item) => (
                <button
                  type="button"
                  onClick={() => navigate(item.id)}
                  class={cn(
                    "flex h-9 items-center justify-between rounded-md px-3 text-sm font-medium",
                    activeView() === item.id
                      ? "bg-surface-3 text-foreground shadow-tile"
                      : "text-muted-foreground hover:bg-surface-2 hover:text-foreground",
                  )}
                >
                  <span>{item.label}</span>
                  <Show when={item.id === "overview" && driftCount() > 0}>
                    <Badge variant="warning">{driftCount()}</Badge>
                  </Show>
                </button>
              )}
            </For>
          </nav>

          <div class="rounded-md border border-border-subtle bg-surface-0 p-2.5 text-xs">
            <div class="flex items-center justify-between">
              <span class="font-medium">Engine</span>
              <Badge variant={connected() ? "success" : "danger"}>{connected() ? "Connected" : "Offline"}</Badge>
            </div>
            <div class="mt-1 truncate font-mono text-[11px] text-muted-foreground">
              seq {status()?.seq ?? 0} • {status()?.watchStatus ?? "stopped"}
            </div>
          </div>
        </aside>

        <main class="min-w-0 flex-1 overflow-y-auto p-6">
          <Show when={notice()}>
            {(n) => (
              <div
                role="status"
                class={cn(
                  "mb-4 flex items-center justify-between gap-3 rounded-md border px-3 py-2 text-sm",
                  n().kind === "error"
                    ? "border-status-error/40 bg-status-error/10 text-status-error"
                    : "border-status-running/40 bg-status-running/10 text-status-running",
                )}
              >
                <span>{n().text}</span>
                <button
                  type="button"
                  class="text-xs underline"
                  onClick={() => setNotice(null)}
                >
                  Dismiss
                </button>
              </div>
            )}
          </Show>

          <Switch>
            <Match when={activeView() === "overview"}>
              <OverviewView />
            </Match>
            <Match when={activeView() === "harnesses"}>
              <HarnessesView />
            </Match>
            <Match when={activeView() === "rules"}>
              <RulesLayersView />
            </Match>
            <Match when={activeView() === "skills"}>
              <SkillsView />
            </Match>
            <Match when={activeView() === "workspace"}>
              <WorkspaceView />
            </Match>
            <Match when={activeView() === "themes"}>
              <ThemePage onError={(msg) => setNotice({ kind: "error", text: msg })} />
            </Match>
            <Match when={activeView() === "settings"}>
              <SettingsView />
            </Match>
          </Switch>
        </main>
      </div>

      {/* Status footer */}
      <footer class="flex h-7 shrink-0 items-center justify-between border-t border-border bg-surface-1 px-3 text-xs text-muted-foreground">
        <div class="flex items-center gap-3 font-mono text-[11px]">
          <span>{status()?.config.activeProfile || "default"}</span>
          <span>repos: {status()?.repos.length ?? 0}</span>
          <span>harnesses: {status()?.harnesses.length ?? 0}</span>
          <span>skills: {status()?.skills.length ?? 0}</span>
        </div>
        <div class="flex items-center gap-1.5">
          <button type="button" class="px-1.5 hover:text-foreground" onClick={zoomOut} title="Zoom out (Ctrl+-)">
            -
          </button>
          <button type="button" class="font-mono text-[11px] hover:text-foreground" onClick={resetZoom} title="Reset zoom (Ctrl+0)">
            {Math.round(zoom() * 100)}%
          </button>
          <button type="button" class="px-1.5 hover:text-foreground" onClick={zoomIn} title="Zoom in (Ctrl++)">
            +
          </button>
        </div>
      </footer>

      <GuardModal />
      <InstallAgentModal />
      <HarnessRuleMergeModal />
    </div>
  );
}
