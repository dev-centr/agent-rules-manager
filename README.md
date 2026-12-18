<a id="readme-top"></a>
<div align="center">
  <img src="assets/icons/agent-rules-manager-mark.svg" alt="Agent Rules Manager" width="72" height="72" />
  <h3 align="center">Agent Rules Manager</h3>
  <p align="center">
    Headless engine, CLI, and desktop manager for layered agent rules, skills, and <code>AgentWorkspace</code> across AI harnesses.
    <br />
    <a href="https://docs.devcentr.org/tools/agent-rules-manager/">Documentation</a>
    &middot;
    <a href="https://github.com/dev-centr/agent-rules-manager/issues">Issues</a>
  </p>
</div>

## Overview

**Agent Rules Manager** (`agent-rules`) catalogs, guards, composes, and syncs layered agent instructions, skills junctions, and `AgentWorkspace` state across AI coding harnesses (`antigravity`, `cursor`, `claude`, `codex`, `opencode`).

* **Headless D + `tgc` engine & CLI (`agent-rules`)** — single static binary built with LDC, `tgc` region memory, FreeCLI `prohelp` (`help.kdl`), local named-pipe/UDS IPC + HTTP/SSE on `127.0.0.1:17355`, `state.kdl` status snapshots, UTCP `/v1/utcp.json`, Stateless Streamable HTTP MCP `/v1/mcp`, and an optional stdio MCP adapter (`agent-rules mcp`) for remote/shell-less environments.
* **Tauri v2 + SolidJS 2 desktop GUI (`AgentRulesManager`)** — thin client with built-in App Essentials Updates & Diagnostics, `@devcentr/theme-engine`, WebMCP (`document.modelContext`), and live SSE updates.
* **Supply-chain injection guard** — inspects incoming commits and diffs in canonical/personal rules repos before pull (`exit 4` / modal review on findings).
* **9-layer instruction explorer** — discovers organization, product, machine, profile, harness, and project layers.
* **Ibex installer & shims** — installs `AgentRulesManager.exe` (Start Menu) alongside the `agent-rules` FreeCLI shim (`~/.local/bin`).

## Installation

### Windows (Ibex / WinGet)

Download `AgentRulesManager-windows-x64-setup.exe` from the latest GitHub Release or install via WinGet once published:

```powershell
winget install DevCentr.AgentRulesManager
```

### Build from source

Requires LDC (`ldc2`), `dub`, `node` >= 22.12, `pnpm` 11, Rust/Cargo, and `ibex` (for installers):

```powershell
dub test --compiler=ldc2
dub build --build=release --compiler=ldc2

# Optional: build Windows NSIS installer into dist/
./scripts/build-installer.ps1 -Plugin nsis
```

## CLI Quick Reference

```powershell
agent-rules status -json
agent-rules repos guard -repo dev-centr/agent-rules -json
agent-rules repos pull -repo dev-centr/agent-rules -json
agent-rules sync --all -json
agent-rules layers inspect -repo <CODE_ROOT>/github.com/dev-centr/rundock -json
agent-rules clean --older-than 7 -json
agent-rules engine run
```

See [help.kdl](help.kdl) or run `agent-rules help` for all commands and options.

## License

MIT — see [LICENSE](LICENSE).
