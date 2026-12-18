---
name: agent-rules-manager
description: Operate Agent Rules Manager via its CLI (`agent-rules`) and `state.kdl` snapshot without wrapping it in a local MCP server. Use to inspect harness drift, guard incoming rules-repo commits against prompt injection, sync skills links, explore 9 instruction layers, and manage AgentWorkspace scratch and utilities.
---

# Agent Rules Manager (`agent-rules`)

Prefer the `agent-rules` CLI (`-json` flag or structured human output) and the published `%LOCALAPPDATA%\DevCentr\RulesManager\state.kdl` file over registering a local wrapper MCP server in local shell-capable harnesses.

## Quick inspection commands

```powershell
agent-rules status -json
agent-rules repos list -json
agent-rules repos fetch -json
agent-rules harnesses status -json
agent-rules skills audit -json
agent-rules layers inspect -repo <CODE_ROOT>/github.com/dev-centr/rundock -json
agent-rules workspace status -json
```

## Safe rules-repo updates (supply-chain guard)

Every rules repository pull must pass the remote guard before merging (`exit 4` means blocked):

```powershell
agent-rules repos guard -repo dev-centr/agent-rules -json
agent-rules repos pull -repo dev-centr/agent-rules -json
```

Only pass `-allow-override` after a human has explicitly reviewed the incoming commits and findings.

## Harness sync & scratch hygiene

```powershell
agent-rules sync --harness antigravity --dry-run -json
agent-rules sync --all -json
agent-rules clean --older-than 7 -json
```

## Remote / shell-less environments

The binary still ships `agent-rules mcp` (`--transport stdio`) strictly for remote or shell-less callers when direct CLI invocation is unavailable.
