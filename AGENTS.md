# Agent Rules Manager — Repository Guide

## Architecture

- `source/` + `client/` — D + `tgc` headless engine, CLI (`agent-rules`), HTTP/SSE server (`127.0.0.1:17355`), local IPC (`\\.\pipe\agent-rules-v1-<user>` / UDS), and stdio MCP fallback.
- `desktop/` — Thin Tauri v2 + SolidJS 2.0 + `solid-ui` + `@devcentr/theme-engine` client. Must stay thin; domain state and Git/filesystem operations live in `source/`.
- `packaging/` — Ibex (`installer.kdl`, `contract.kdl`), WinGet (`packaging/winget/`), and Homebrew (`packaging/homebrew/`) manifests.
- `skills/agent-rules-manager/SKILL.md` — Canonical CLI-first (`-json` + `state.kdl`) agent skill. Do not register `agent-rules mcp` in local shell harnesses.

## Build & Verification

- Always pass `--compiler=ldc2` when invoking `dub`.
- Keep all subprocesses silent on Windows (`Config.suppressConsole` in D, `CREATE_NO_WINDOW` in Rust).
- Verify changes with:
  - `dub test --compiler=ldc2`
  - `dub build --build=release --compiler=ldc2`
  - `./tests/smoke.ps1 -Exe .\agent-rules.exe`
  - `cd desktop; pnpm build`
  - `cd desktop\src-tauri; cargo test`
