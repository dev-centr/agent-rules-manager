import { createSignal } from "solid-js";
import * as api from "~/api";
import type {
  DevCentrStatus,
  EngineInfo,
  GuardReport,
  RuleLayer,
  StatusSnapshot,
  SyncActionResult,
  ViewId,
} from "~/types";

const [status, setStatus] = createSignal<StatusSnapshot | null>(null);
const [engineInfo, setEngineInfo] = createSignal<EngineInfo | null>(null);
const [connected, setConnected] = createSignal(false);
const [booting, setBooting] = createSignal(true);
const [busyAction, setBusyAction] = createSignal<string | null>(null);
const [notice, setNotice] = createSignal<{ kind: "ok" | "error"; text: string } | null>(null);

const [activeView, setActiveView] = createSignal<ViewId>("overview");
const [history, setHistory] = createSignal<ViewId[]>(["overview"]);
const [historyIdx, setHistoryIdx] = createSignal(0);

const [selectedHarness, setSelectedHarness] = createSignal<string>("");
const [selectedSkill, setSelectedSkill] = createSignal<string>("");
const [selectedRepoPath, setSelectedRepoPath] = createSignal<string>("");
const [layers, setLayers] = createSignal<RuleLayer[]>([]);

const [guardRepoName, setGuardRepoName] = createSignal<string | null>(null);
const [guardReport, setGuardReport] = createSignal<GuardReport | null>(null);
const [guardLoading, setGuardLoading] = createSignal(false);

const [installModalOpen, setInstallModalOpen] = createSignal(false);
const [ruleMergeHarness, setRuleMergeHarness] = createSignal<string | null>(null);

const [devcentr, setDevcentr] = createSignal<DevCentrStatus>({ installed: false, path: null, protocol: false });

export {
  status,
  engineInfo,
  connected,
  setConnected,
  booting,
  busyAction,
  notice,
  setNotice,
  activeView,
  selectedHarness,
  setSelectedHarness,
  selectedSkill,
  setSelectedSkill,
  selectedRepoPath,
  layers,
  guardRepoName,
  setGuardRepoName,
  guardReport,
  guardLoading,
  installModalOpen,
  setInstallModalOpen,
  ruleMergeHarness,
  setRuleMergeHarness,
  devcentr,
};

export function navigate(view: ViewId) {
  if (view === activeView()) return;
  const h = history().slice(0, historyIdx() + 1);
  h.push(view);
  setHistory(h);
  setHistoryIdx(h.length - 1);
  setActiveView(view);
}

export function canGoBack() {
  return historyIdx() > 0;
}

export function canGoForward() {
  return historyIdx() < history().length - 1;
}

export function goBack() {
  if (!canGoBack()) return;
  const nextIdx = historyIdx() - 1;
  setHistoryIdx(nextIdx);
  setActiveView(history()[nextIdx]);
}

export function goForward() {
  if (!canGoForward()) return;
  const nextIdx = historyIdx() + 1;
  setHistoryIdx(nextIdx);
  setActiveView(history()[nextIdx]);
}

function showOk(text: string) {
  setNotice({ kind: "ok", text });
}

function showErr(e: unknown) {
  setNotice({ kind: "error", text: e instanceof Error ? e.message : String(e) });
}

export async function bootstrapApp() {
  setBooting(true);
  try {
    const [boot, dc] = await Promise.all([api.ensureEngine(), api.devcentrStatus().catch(() => ({ installed: false, protocol: false }))]);
    setDevcentr(dc);
    if (boot.running) {
      setConnected(true);
      if (boot.info) setEngineInfo(boot.info);
      await refreshStatus();
    } else if (boot.error) {
      setNotice({ kind: "error", text: boot.error });
    }
  } catch (e) {
    showErr(e);
  } finally {
    setBooting(false);
  }
}

export async function refreshStatus(opts?: { fetch?: boolean }) {
  try {
    const [snap, info] = await Promise.all([
      api.fetchStatus({ fetch: opts?.fetch, repo: selectedRepoPath() }),
      api.getEngineInfo().catch(() => null),
    ]);
    setStatus(snap);
    setLayers(snap.layers);
    if (info) setEngineInfo(info);
    setConnected(true);
    if (!selectedHarness() && snap.harnesses.length) {
      setSelectedHarness(snap.harnesses[0].name);
    }
    if (!selectedSkill() && snap.skills.length) {
      setSelectedSkill(snap.skills[0].name);
    }
  } catch (e) {
    setConnected(false);
    showErr(e);
  }
}

export async function runFetchRemotes(repo?: string) {
  setBusyAction(repo ? `Fetching ${repo}…` : "Fetching remote agent-rules repos…");
  try {
    await api.fetchRemotes(repo);
    await refreshStatus();
    showOk(repo ? `Fetched ${repo}.` : "Fetched all agent-rules remotes.");
  } catch (e) {
    showErr(e);
  } finally {
    setBusyAction(null);
  }
}

export async function requestGuardedPullDialog(repo: string) {
  setGuardRepoName(repo);
  setGuardReport(null);
  setGuardLoading(true);
  try {
    await api.fetchRemotes(repo);
    const rep = await api.runRepoGuard(repo);
    setGuardReport(rep);
    await refreshStatus();
  } catch (e) {
    showErr(e);
    setGuardRepoName(null);
  } finally {
    setGuardLoading(false);
  }
}

export async function applyGuardedPull(repo: string, allowOverride = false) {
  setBusyAction(`Pulling ${repo}…`);
  try {
    const res = await api.pullRepoGuarded(repo, allowOverride);
    setGuardReport(res.guard);
    await refreshStatus();
    if (res.ok) {
      showOk(res.message);
      setGuardRepoName(null);
    } else {
      setNotice({ kind: "error", text: res.message });
    }
  } catch (e) {
    showErr(e);
  } finally {
    setBusyAction(null);
  }
}

export async function runPushRepo(repo: string) {
  setBusyAction(`Pushing ${repo}…`);
  try {
    const res = await api.pushRepo(repo);
    await refreshStatus();
    if (res.ok) showOk(`Pushed ${res.repo.name}.`);
    else setNotice({ kind: "error", text: res.repo.lastError || "Push failed." });
  } catch (e) {
    showErr(e);
  } finally {
    setBusyAction(null);
  }
}

export async function runHarnessSync(opts: { harness?: string; all?: boolean; fetch?: boolean; force?: boolean }): Promise<SyncActionResult[]> {
  setBusyAction(opts.harness ? `Syncing ${opts.harness}…` : "Syncing harnesses…");
  try {
    const res = await api.syncHarnesses(opts);
    await refreshStatus();
    const count = res.results.reduce((acc, r) => acc + r.linked.length + r.repaired.length, 0);
    const errs = res.results.flatMap((r) => r.errors);
    if (errs.length) setNotice({ kind: "error", text: errs.join("; ") });
    else showOk(`Sync complete (${count} skill link${count === 1 ? "" : "s"} updated).`);
    return res.results;
  } catch (e) {
    showErr(e);
    return [];
  } finally {
    setBusyAction(null);
  }
}

export async function selectProjectRepo(repoPath: string) {
  setSelectedRepoPath(repoPath);
  try {
    const res = await api.fetchLayers(repoPath);
    setLayers(res.layers);
  } catch (e) {
    showErr(e);
  }
}
