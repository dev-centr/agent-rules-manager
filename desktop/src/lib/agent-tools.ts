import { fetchInstallPrompt, inspectHarnessRules } from "~/api";
import { parseHex } from "@devcentr/theme-engine";
import {
  clearThemeColors,
  darkThemeId,
  lightThemeId,
  selectTheme,
  setThemeColors,
  theme,
  themeEntries,
  themeInputColors,
} from "./theme";
import {
  activeView,
  navigate,
  refreshStatus,
  requestGuardedPullDialog,
  runHarnessSync,
  status,
} from "~/store";
import type { ViewId } from "~/types";

interface WebMcpTool {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
  execute: (args: Record<string, unknown>) => Promise<string> | string;
}

/** Feature-detected WebMCP tools (`document.modelContext`). No-op when absent. */
export function registerAgentTools() {
  const mc = (document as Document & { modelContext?: { registerTool: (tool: WebMcpTool) => void } }).modelContext;
  if (!mc) return;

  mc.registerTool({
    name: "list_themes",
    description: "List Agent Rules Manager themes. Light and dark slots are selected independently.",
    inputSchema: { type: "object", properties: {} },
    execute: () =>
      JSON.stringify({
        lightId: lightThemeId(),
        darkId: darkThemeId(),
        mode: theme(),
        themes: themeEntries().map((e) => ({
          id: e.id,
          name: e.name,
          scheme: e.scheme,
          builtin: e.builtin,
          inputs: e.inputs,
        })),
      }),
  });

  mc.registerTool({
    name: "apply_theme",
    description: "Select a theme for its scheme slot (light or dark).",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"] },
    execute: ({ id }) =>
      JSON.stringify({
        ok: selectTheme(String(id ?? "")),
        lightId: lightThemeId(),
        darkId: darkThemeId(),
      }),
  });

  mc.registerTool({
    name: "set_theme_inputs",
    description: "Set input hex colors for a recipe theme, or empty array to reset.",
    inputSchema: {
      type: "object",
      properties: { id: { type: "string" }, colors: { type: "array", items: { type: "string" } } },
      required: ["id", "colors"],
    },
    execute: ({ id, colors }) => {
      const themeId = String(id ?? "");
      const list = Array.isArray(colors) ? colors.map((c) => String(c)) : [];
      if (!list.length || list.every((c) => !c.trim())) {
        clearThemeColors(themeId);
        return JSON.stringify({ ok: true, colors: themeInputColors(themeId) });
      }
      if (list.some((c) => !parseHex(c))) {
        return JSON.stringify({ ok: false, error: "Pass hex colors such as #9D4B25." });
      }
      const ok = setThemeColors(themeId, list);
      return JSON.stringify({ ok, colors: themeInputColors(themeId) });
    },
  });

  mc.registerTool({
    name: "get_rules_drift_status",
    description: "Return summary drift status across agent-rules repositories, harnesses, skill audit counts, prereqs, and AgentWorkspace.",
    inputSchema: {
      type: "object",
      properties: { refresh: { type: "boolean" } },
    },
    execute: async ({ refresh }) => {
      if (refresh) await refreshStatus();
      const s = status();
      if (!s) return JSON.stringify({ ready: false });
      return JSON.stringify({
        ready: true,
        hostname: s.hostname,
        lastRefreshAt: s.lastRefreshAt,
        repos: s.repos.map((r) => ({ name: r.name, role: r.role, state: r.state, head: r.head, ahead: r.ahead, behind: r.behind, dirty: r.dirty })),
        harnesses: s.harnesses.map((h) => ({ name: h.name, driftState: h.driftState, syncedLabel: h.syncedLabel, commitsBehind: h.commitsBehind })),
        scratchBytes: s.workspace.totalScratchBytes,
      });
    },
  });

  mc.registerTool({
    name: "list_harnesses",
    description: "List configured and discovered AI coding harnesses with their rule paths and skill roots.",
    inputSchema: { type: "object", properties: {} },
    execute: () => JSON.stringify(status()?.harnesses ?? []),
  });

  mc.registerTool({
    name: "list_rules_repos",
    description: "List discovered local and remote agent-rules repositories.",
    inputSchema: { type: "object", properties: {} },
    execute: () => JSON.stringify(status()?.repos ?? []),
  });

  mc.registerTool({
    name: "list_skills_matrix",
    description: "Return the cross-harness skill installation audit matrix.",
    inputSchema: { type: "object", properties: {} },
    execute: () => JSON.stringify({ skills: status()?.skills ?? [], matrix: status()?.matrix ?? [] }),
  });

  mc.registerTool({
    name: "inspect_workspace",
    description: "Inspect AgentWorkspace junction health, utilities, scratch buckets, sessions, and read-only spill roots.",
    inputSchema: { type: "object", properties: {} },
    execute: () => JSON.stringify(status()?.workspace ?? null),
  });

  mc.registerTool({
    name: "navigate_view",
    description: "Switch the active view in Agent Rules Manager.",
    inputSchema: {
      type: "object",
      properties: {
        view: { type: "string", enum: ["overview", "harnesses", "rules", "skills", "workspace", "themes", "settings"] },
      },
      required: ["view"],
    },
    execute: ({ view }) => {
      const v = String(view ?? "overview") as ViewId;
      navigate(v);
      return JSON.stringify({ ok: true, activeView: activeView() });
    },
  });

  mc.registerTool({
    name: "request_harness_sync",
    description: "Run deterministic quota-free skill junction sync for a harness (requires explicit confirm=true).",
    inputSchema: {
      type: "object",
      properties: {
        harness: { type: "string" },
        confirm: { type: "boolean", description: "Must be true to apply filesystem junction changes." },
      },
      required: ["harness", "confirm"],
    },
    execute: async ({ harness, confirm }) => {
      if (confirm !== true) {
        return JSON.stringify({ ok: false, gated: true, message: "Explicit human confirmation (confirm=true) required." });
      }
      const res = await runHarnessSync({ harness: String(harness), all: false });
      return JSON.stringify({ ok: true, source: "agent", results: res });
    },
  });

  mc.registerTool({
    name: "get_install_prompt",
    description: "Return the universal seed prompt for bootstrapping an AI agent across all 9 rule layers and 3 sandboxed workflows.",
    inputSchema: {
      type: "object",
      properties: { workspace: { type: "string" } },
    },
    execute: async ({ workspace }) => {
      const res = await fetchInstallPrompt(typeof workspace === "string" ? workspace : "");
      return JSON.stringify(res);
    },
  });

  mc.registerTool({
    name: "inspect_harness_rules",
    description: "Inspect a harness's target rules file, read/write permissions, and user customizations without editing disk.",
    inputSchema: {
      type: "object",
      properties: { harness: { type: "string" } },
      required: ["harness"],
    },
    execute: async ({ harness }) => {
      const res = await inspectHarnessRules(String(harness ?? ""));
      return JSON.stringify(res);
    },
  });

  mc.registerTool({
    name: "request_guarded_repo_pull",
    description: "Open the Supply-Chain Guard diff inspector for a repo before pulling.",
    inputSchema: {
      type: "object",
      properties: { repo: { type: "string" } },
      required: ["repo"],
    },
    execute: async ({ repo }) => {
      await requestGuardedPullDialog(String(repo ?? ""));
      navigate("rules");
      return JSON.stringify({ ok: true, openedGuardFor: String(repo ?? "") });
    },
  });
}
