import { invoke } from "@tauri-apps/api/core";
import type {
  ArmConfig,
  BootstrapResult,
  DevCentrStatus,
  EngineBootstrapStatus,
  EngineInfo,
  GuardReport,
  HarnessRulesApply,
  HarnessRulesDiff,
  HarnessRulesInspect,
  InstallPromptResult,
  MountResult,
  PullResult,
  RuleLayer,
  ScratchCleanResult,
  StatusSnapshot,
  SyncActionResult,
} from "./types";

async function apiGet<T>(path: string): Promise<T> {
  return invoke<T>("api", { method: "GET", path, body: null });
}

async function apiPost<T>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  return invoke<T>("api", { method: "POST", path, body });
}

export const ensureEngine = () => invoke<EngineBootstrapStatus>("ensure_engine");
export const getEngineInfo = () => apiGet<EngineInfo>("/v1/engine");
export const shutdownEngine = () => apiPost<{ stopping: boolean }>("/v1/engine/shutdown");

export const fetchStatus = (opts?: { fetch?: boolean; repo?: string }) => {
  const qs = new URLSearchParams();
  if (opts?.fetch) qs.set("fetch", "true");
  if (opts?.repo) qs.set("repo", opts.repo);
  const q = qs.toString();
  return apiGet<StatusSnapshot>(q ? `/v1/status?${q}` : "/v1/status");
};

export const fetchRemotes = (repo?: string) =>
  apiPost<{ repos: StatusSnapshot["repos"] }>("/v1/repos/fetch", repo ? { repo } : {});

export const runRepoGuard = (repo: string) => apiPost<GuardReport>("/v1/repos/guard", { repo });

export const pullRepoGuarded = (repo: string, allowOverride = false) =>
  apiPost<PullResult>("/v1/repos/pull", { repo, allowOverride });

export const pushRepo = (repo: string) =>
  apiPost<{ ok: boolean; repo: StatusSnapshot["repos"][number] }>("/v1/repos/push", { repo });

export const syncHarnesses = (opts: {
  harness?: string;
  all?: boolean;
  fetch?: boolean;
  push?: boolean;
  dryRun?: boolean;
  force?: boolean;
}) => apiPost<{ results: SyncActionResult[] }>("/v1/harnesses/sync", opts);

export const fetchLayers = (repo = "", read = "") => {
  const qs = new URLSearchParams();
  if (repo) qs.set("repo", repo);
  if (read) qs.set("read", read);
  const q = qs.toString();
  return apiGet<{ layers: RuleLayer[]; content?: string }>(q ? `/v1/layers?${q}` : "/v1/layers");
};

export const cleanScratch = (olderThanDays: number, dryRun = false) =>
  apiPost<ScratchCleanResult>("/v1/workspace/clean", { olderThanDays, dryRun });

export const runCompose = () =>
  apiPost<{ ok: boolean; composedPath: string; profile: string }>("/v1/compose");

export const updateConfig = (patch: Partial<Pick<ArmConfig, "autoPush" | "syncIntervalSec" | "remoteFetchIntervalSec">>) =>
  apiPost<ArmConfig>("/v1/config", patch);

export const openUrl = (url: string) => invoke<void>("open_url", { url });
export const openPath = (path: string) => invoke<void>("open_path", { path });
export const revealPath = (path: string) => invoke<void>("reveal_path", { path });
export const readTextPreview = (path: string) => invoke<string>("read_text_preview", { path });
export const setZoom = (scale: number) => invoke<void>("set_zoom", { scale });

export const devcentrStatus = () => invoke<DevCentrStatus>("devcentr_status");
export const openInDevCentr = (path = "") => invoke<void>("open_in_devcentr", { path });
export const installDevCentr = () =>
  invoke<{ method: string; started: boolean; command?: string; message: string; url: string }>("install_devcentr");

export const autostartStatus = () => invoke<boolean>("autostart_status");
export const setAutostart = (enabled: boolean) => invoke<boolean>("set_autostart", { enabled });
export const quitApp = () => invoke<void>("quit_app");

export const saveThemeFile = (suggestedName: string, contents: string) =>
  invoke<string | null>("save_theme_file", { suggestedName, contents });
export const openThemeFile = () => invoke<string | null>("open_theme_file");
export const publishThemeDiscussion = (title: string, body: string) =>
  invoke<string>("publish_theme_discussion", { title, body });

export const fetchBootstrap = () => apiGet<BootstrapResult>("/v1/bootstrap");
export const generateBootstrap = (out?: string) =>
  apiPost<BootstrapResult>("/v1/bootstrap", out ? { out } : {});
export const fetchInstallPrompt = (workspace = "") =>
  apiGet<InstallPromptResult>(
    workspace ? `/v1/install-prompt?workspace=${encodeURIComponent(workspace)}` : "/v1/install-prompt",
  );

export const fetchMountStatus = (workspace: string) =>
  apiGet<MountResult>(`/v1/mount/status?workspace=${encodeURIComponent(workspace)}`);
export const mountWorkspace = (opts: { workspace: string; org?: string; copy?: boolean; localExclude?: boolean }) =>
  apiPost<MountResult>("/v1/mount", opts);
export const unmountWorkspace = (workspace: string) =>
  apiPost<MountResult>("/v1/unmount", { workspace });

export const inspectHarnessRules = (harness: string) =>
  apiGet<HarnessRulesInspect>(`/v1/harnesses/${encodeURIComponent(harness)}/rules`);
export const diffHarnessRules = (harness: string, mode = "managed-block", content = "") =>
  apiPost<HarnessRulesDiff>(`/v1/harnesses/${encodeURIComponent(harness)}/rules/diff`, { mode, content });
export const applyHarnessRules = (
  harness: string,
  opts: { mode?: string; content?: string; yes: boolean },
) => apiPost<HarnessRulesApply>(`/v1/harnesses/${encodeURIComponent(harness)}/rules/apply`, opts);
