/// Daemon-free bootstrap generator ($CODE_ROOT/AGENT-BOOTSTRAP.md) and universal seed prompt.
module arm.bootstrap;

import std.algorithm.sorting : sort;
import std.array : appender, join;
import std.file : exists, mkdirRecurse, write;
import std.json;
import std.path : buildNormalizedPath, buildPath, dirName;
import std.process : environment;
import std.string : strip, toLower;

import arm.config : detectHostname, RulesConfig;
import arm.harnesses : appendMissingHarnessStubs, renderInitialHarnessMd;
import arm.model : isoNow, normSlashes;
import arm.repos : discoverRulesRepos, inspectRepo, RepoStatus;

struct MachineFileInitItem
{
	string path;
	string role;
	string action; // "created" | "updated" | "exists"
}

struct BootstrapResult
{
	string outputPath;
	string codeRoot;
	string canonicalRepo;
	string personalRepo;
	string[] orgRepos;
	MachineFileInitItem[] initializedFiles;
	string generatedAt;
	int byteCount;
	string content;
}

private string renderInitialMachineMd(const RulesConfig cfg)
{
	auto buf = appender!string();
	buf.put("# Machine (workstation - machine-local; do not commit)\n\n");
	buf.put("- **CODE_ROOT:** `" ~ cfg.codeRoot ~ "` (counter: 1)\n");
	auto host = detectHostname();
	if (host.length)
		buf.put("- **HOSTNAME:** `" ~ host ~ "` (counter: 1)\n");
	version (Windows)
		buf.put("- **ENVIRONMENT:** `windows` (counter: 1)\n");
	else version (OSX)
		buf.put("- **ENVIRONMENT:** `macos` (counter: 1)\n");
	else
		buf.put("- **ENVIRONMENT:** `linux` (counter: 1)\n");
	buf.put("\n## Paths\n\n");
	buf.put("<!-- Add machine-local tool paths and PATH gaps here (e.g., SDKs, compilers). -->\n\n");
	buf.put("<!-- hive-watch:begin -->\n<!-- hive-watch:end -->\n\n");
	buf.put("<!-- github-access:begin -->\n<!-- github-access:end -->\n");
	return buf.data;
}

private string renderInitialAlwaysPushRepos(const RepoStatus[] statuses)
{
	auto buf = appender!string();
	buf.put("{\n");
	buf.put("  // Machine-local always-push repository catalog (never commit).\n");
	buf.put("  // Repos listed here are committed and pushed in the same run.\n");
	buf.put("  schema: 'devcentr.always-push-repos/v1',\n");
	buf.put("  repos: [\n");
	foreach (st; statuses)
	{
		if (st.role == "canonical" || st.role == "personal")
			buf.put("    { path: '" ~ normSlashes(st.path) ~ "', role: '" ~ st.role ~ "' },\n");
	}
	buf.put("  ],\n");
	buf.put("}\n");
	return buf.data;
}

/// Deterministically initialize machine-local agent files and AgentWorkspace folders with zero token spend.
/// Existing files are never overwritten; `syncHarnessStubs` only appends missing `## Harness: <slug>` stubs.
MachineFileInitItem[] initMachineFiles(const RulesConfig cfg, const RepoStatus[] statuses = null, bool syncHarnessStubs = false)
{
	MachineFileInitItem[] items;

	// 1. AgentWorkspace directory structure
	auto wsRoot = cfg.agentWorkspaceRoot;
	if (wsRoot.length)
	{
		foreach (sub; [buildPath("temp", "scratch"), "utilities", "sessions"])
		{
			auto dir = buildPath(wsRoot, sub);
			if (!exists(dir))
			{
				mkdirRecurse(dir);
				items ~= MachineFileInitItem(dir, "workspace-dir", "created");
			}
			else
				items ~= MachineFileInitItem(dir, "workspace-dir", "exists");
		}
	}

	if (!cfg.codeRoot.length)
		return items;
	mkdirRecurse(cfg.codeRoot);

	// 2. $CODE_ROOT/harness.md (canonical ## Shared + explicit ## Harness: <slug> blocks)
	auto harnessPath = cfg.harnessMdPath.length ? cfg.harnessMdPath : buildPath(cfg.codeRoot, "harness.md");
	if (!exists(harnessPath))
	{
		mkdirRecurse(dirName(harnessPath));
		write(harnessPath, renderInitialHarnessMd(cfg.codeRoot, wsRoot));
		items ~= MachineFileInitItem(harnessPath, "harness-md", "created");
	}
	else if (syncHarnessStubs)
	{
		string[] added;
		if (appendMissingHarnessStubs(harnessPath, added))
			items ~= MachineFileInitItem(harnessPath, "harness-md", "updated");
		else
			items ~= MachineFileInitItem(harnessPath, "harness-md", "exists");
	}
	else
		items ~= MachineFileInitItem(harnessPath, "harness-md", "exists");

	// 3. $CODE_ROOT/machine.md
	auto machinePath = buildPath(cfg.codeRoot, "machine.md");
	if (!exists(machinePath))
	{
		write(machinePath, renderInitialMachineMd(cfg));
		items ~= MachineFileInitItem(machinePath, "machine-md", "created");
	}
	else
		items ~= MachineFileInitItem(machinePath, "machine-md", "exists");

	// 4. $CODE_ROOT/always-push-repos.json5
	auto alwaysPushPath = buildPath(cfg.codeRoot, "always-push-repos.json5");
	if (!exists(alwaysPushPath))
	{
		write(alwaysPushPath, renderInitialAlwaysPushRepos(statuses));
		items ~= MachineFileInitItem(alwaysPushPath, "always-push-catalog", "created");
	}
	else
		items ~= MachineFileInitItem(alwaysPushPath, "always-push-catalog", "exists");

	return items;
}

/// Discover layered agent-rules repositories, optionally initialize missing machine-local files,
/// and generate a self-contained `$CODE_ROOT/AGENT-BOOTSTRAP.md`.
BootstrapResult generateBootstrapDoc(const RulesConfig cfg, string outPathOverride = "",
	bool initFiles = true, bool syncHarnessStubs = false)
{
	BootstrapResult res;
	res.codeRoot = cfg.codeRoot;
	res.outputPath = outPathOverride.length ? outPathOverride : buildPath(cfg.codeRoot, "AGENT-BOOTSTRAP.md");
	res.generatedAt = isoNow();

	auto discovered = discoverRulesRepos(cfg);
	RepoStatus[] statuses;
	foreach (d; discovered)
	{
		auto st = inspectRepo(d.path, d.role, false);
		statuses ~= st;
		if (st.role == "canonical" && !res.canonicalRepo.length)
			res.canonicalRepo = st.path;
		else if (st.role == "personal" && !res.personalRepo.length)
			res.personalRepo = st.path;
		else if (st.role == "org-wrapper")
			res.orgRepos ~= st.path;
	}
	res.orgRepos.sort!((a, b) => a.toLower < b.toLower);

	if (initFiles)
		res.initializedFiles = initMachineFiles(cfg, statuses, syncHarnessStubs);

	auto codeCanon = cfg.codeRoot.length ? buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules") : "";
	auto canonDir = res.canonicalRepo.length
		? res.canonicalRepo
		: ((codeCanon.length && exists(codeCanon)) ? codeCanon : cfg.rulesRepoPath);
	auto installAgent = buildPath(canonDir, "INSTALL-AGENT.md");

	auto buf = appender!string();
	buf.put("# Agent Rules Bootstrap (`AGENT-BOOTSTRAP.md`)\n\n");
	buf.put("Generated by `agent-rules bootstrap` (`dev-centr/agent-rules-manager`) on " ~ res.generatedAt ~ ".\n");
	buf.put("Follow this file BEFORE editing any repository files or harness rules.\n\n");

	buf.put("## 1. 9-Layer Precedence Model (Never Skip Personal or Org Layers)\n\n");
	buf.put("1. **Portable** (`" ~ canonDir ~ "\\user.md` + `general/*.md`): baseline cross-org rules.\n");
	buf.put("2. **Personal** (`" ~ (res.personalRepo.length ? res.personalRepo : personalOverlayPath(cfg)) ~ "\\user.md`): personal fork/deltas (never override Org policy).\n");
	buf.put("3. **Org** (`$CODE_ROOT/<host>/<owner>/agent-rules/AGENTS.md`): wins over Portable/Personal where they disagree.\n");
	buf.put("4. **Project** (`<repo>/AGENTS.md` + repo-local overrides): repo-specific constraints.\n");
	buf.put("5. **House** (`general/creator.md` when org overlay adopts house defaults).\n");
	buf.put("6. **Machine** (`" ~ buildPath(cfg.codeRoot, "machine.md") ~ "` — never commit).\n");
	buf.put("7. **Harness** (`" ~ cfg.harnessMdPath ~ "` — per-harness sync state, never commit).\n");
	buf.put("8. **Product** (`" ~ buildPath(cfg.codeRoot, "github.com", "dev-centr", "devcentr-agent-rules", "AGENTS.md") ~ "` if acting via product).\n");
	buf.put("9. **Skills** (`" ~ buildPath(canonDir, "skills", "CATALOG.md") ~ "` — load matching `SKILL.md` on demand).\n\n");
	buf.put("Canonical seed spec: `" ~ installAgent ~ "`\n\n");

	buf.put("## 2. Discovered Rule Repositories on This Workstation\n\n");
	buf.put("| Repo | Role | Path | HEAD | Release Tag |\n");
	buf.put("| --- | --- | --- | --- | --- |\n");
	foreach (st; statuses)
	{
		buf.put("| `" ~ st.name ~ "` | `" ~ st.role ~ "` | `" ~ st.path ~ "` | `"
			~ (st.head.length ? st.head : "-") ~ "` | `"
			~ (st.nearestTag.length ? st.nearestTag : "none") ~ "` |\n");
	}
	if (statuses.length == 0)
		buf.put("| (none discovered) | - | `" ~ cfg.codeRoot ~ "` | - | - |\n");
	buf.put("\n");

	buf.put("## 3. Detect Session Permissions & Choose Workflow Mode (1, 2, or 3)\n\n");
	buf.put("Probe what your current session can reach before proceeding:\n\n");
	buf.put("- **Mode 1 — Direct Host Filesystem (Unrestricted):** You can read paths under `" ~ cfg.codeRoot ~ "` directly. Read layers straight from disk, check `harness.md`, and run `agent-rules sync` / `agent-rules status -json` if needed.\n");
	buf.put("- **Mode 2 — Workspace-Jailed Filesystem (Shell Available):** If reads outside the workspace fail or are blocked, run:\n");
	buf.put("  `agent-rules mount --workspace .`\n");
	buf.put("  This surfaces `.agent-rules/{canonical,personal,org,skills}` + `.agent-rules/BOOTSTRAP.md` inside the repo (using NTFS junctions / POSIX symlinks / `--copy`) and automatically protects `.gitignore` (or `.git/info/exclude` with `--local-exclude`). Read `./.agent-rules/...` directly and clean up with `agent-rules unmount --workspace .` if needed.\n");
	buf.put("- **Mode 3 — Strict Sandbox / Shell-less / Aggregator Interface:** Use `agent-rules bundle -json` / `agent-rules read <ref> -json` (if `agent-rules` CLI is permitted), loopback UTCP (`GET http://127.0.0.1:" ~ cfg.ipcPort.to!string() ~ "/v1/utcp.json`), Stateless Streamable HTTP MCP (`POST http://127.0.0.1:" ~ cfg.ipcPort.to!string() ~ "/v1/mcp`), or stdio `agent-rules mcp`.\n\n");

	buf.put("## 4. Extrapolate Target Harness Filenames (Never Hardcode `RULES.md`)\n\n");
	buf.put("Do NOT assume a harness uses `RULES.md`. Detect your own harness rule file convention and skill root before editing:\n\n");
	buf.put("| Harness | Always-On Rules Surface | Local Rules / Skills |\n");
	buf.put("| --- | --- | --- |\n");
	buf.put("| OpenCode / Codex / Generic | `AGENTS.md` (global `~/.config/opencode/AGENTS.md` or `~/.codex/AGENTS.md`) | `skills/` |\n");
	buf.put("| Claude Code | `~/.claude/CLAUDE.md` + `<repo>/CLAUDE.md` | `~/.claude/rules/`, `~/.claude/skills/` |\n");
	buf.put("| Antigravity | `~/.gemini/GEMINI.md` | `~/.gemini/config/plugins/agent-rules-local/rules/`, `~/.gemini/config/skills/` |\n");
	buf.put("| Cursor | `.cursor/rules/*.mdc` / User Rules | `~/.cursor/rules/`, `~/.cursor/skills/` |\n");
	buf.put("| Windsurf / Copilot | `.windsurfrules` / `.github/copilot-instructions.md` | workspace rules |\n\n");

	buf.put("## 5. Incompatibility Rejection & Alert Gate\n\n");
	buf.put("If ANY of the following is true, **STOP immediately** and emit a structured `AGENT-RULES-INCOMPATIBLE` alert to the user explaining which condition failed and what human step is needed:\n\n");
	buf.put("1. Your harness has no writable persistent rule/instruction surface AND cannot load rules via Mode 1, Mode 2 (`mount`), or Mode 3 (`bundle` / UTCP / MCP).\n");
	buf.put("2. Your harness silently strips/ignores custom instructions or drops project `AGENTS.md` / personal overrides.\n");
	buf.put("3. File permissions prevent reading your own harness rules (run `agent-rules harnesses inspect <id>` first).\n\n");

	buf.put("## 6. Non-Destructive Harness Rule Merge (Always Read Before & After)\n\n");
	buf.put("Never overwrite existing user-authored harness rules! Inspect and diff first:\n\n");
	buf.put("```text\n");
	buf.put("agent-rules harnesses inspect <harness-id>\n");
	buf.put("agent-rules harnesses diff <harness-id>\n");
	buf.put("agent-rules harnesses apply <harness-id> --yes   # creates backup + verifies after-read\n");
	buf.put("```\n\n");
	buf.put("Only update inside `<!-- agent-rules:begin -->` ... `<!-- agent-rules:end -->` so all custom user rules remain untouched.\n\n");
	buf.put("## 7. User-Created Machine Files Catalog\n\n");
	buf.put("Zero-token deterministic initialization runs before any agent touches these files. Full catalog: `" ~ buildPath(canonDir, "general", "machine-files-catalog.md") ~ "`.\n\n");
	buf.put("| File | Status | Role |\n");
	buf.put("| --- | --- | --- |\n");
	foreach (item; res.initializedFiles)
		buf.put("| `" ~ item.path ~ "` | `" ~ item.action ~ "` | `" ~ item.role ~ "` |\n");
	if (!res.initializedFiles.length)
		buf.put("| `(skipped via --bootstrap-only)` | `-` | `-` |\n");

	res.content = buf.data;
	res.byteCount = cast(int) res.content.length;

	mkdirRecurse(dirName(res.outputPath));
	write(res.outputPath, res.content);
	return res;
}

import std.conv : to;

/// Personal overlay path for this workstation. Uses the discovered clone when present.
private string personalOverlayPath(const RulesConfig cfg)
{
	foreach (d; discoverRulesRepos(cfg))
	{
		if (d.role == "personal")
			return d.path;
	}
	auto user = environment.get("GITHUB_USER", "");
	if (user.length && cfg.codeRoot.length)
		return buildPath(cfg.codeRoot, "github.com", user, "agent-rules");
	if (cfg.codeRoot.length)
		return buildPath(cfg.codeRoot, "github.com", "<user>", "agent-rules");
	return "$CODE_ROOT/github.com/<user>/agent-rules";
}

/// Build the concise, self-contained universal seed prompt for bootstrapping any AI coding agent or harness.
string buildInstallPrompt(const RulesConfig cfg, string workspacePath = "")
{
	auto bootstrapPath = buildPath(cfg.codeRoot, "AGENT-BOOTSTRAP.md");
	auto codeCanon = cfg.codeRoot.length ? buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules") : "";
	auto canonRepo = (codeCanon.length && exists(codeCanon)) ? codeCanon : cfg.rulesRepoPath;
	auto canonInstall = buildPath(canonRepo, "INSTALL-AGENT.md");
	auto personalRepo = personalOverlayPath(cfg);
	auto wsNote = workspacePath.length ? workspacePath : "<workspace>";

	auto buf = appender!string();
	buf.put("Bootstrap yourself into DevCentr's layered agent-rules system:\n\n");
	buf.put("1. **Discover all rule layers (Portable + Personal + Org + Repo):**\n");
	buf.put("   Read `" ~ bootstrapPath ~ "` and `" ~ canonInstall ~ "`.\n");
	buf.put("   Always apply canonical `" ~ canonRepo ~ "`, the personal overlay (`" ~ personalRepo ~ "`), the active org wrapper (`$CODE_ROOT/<host>/<owner>/agent-rules/AGENTS.md`), and repo `AGENTS.md` (Org wins over Portable/Personal; Project does not override Org).\n\n");
	buf.put("2. **Probe your session permissions first and pick Mode 1, 2, or 3:**\n");
	buf.put("   - **Mode 1 (Unrestricted host access):** Read rule repos directly from `" ~ cfg.codeRoot ~ "` and skills from your `SKILLS_DISCOVERY_ROOT`.\n");
	buf.put("   - **Mode 2 (Workspace-jailed FS + shell):** Run `agent-rules mount --workspace \"" ~ wsNote ~ "\"` so `.agent-rules/{canonical,personal,org,skills}` & `BOOTSTRAP.md` appear inside the workspace (auto-gitignored). Read `./.agent-rules/...` directly.\n");
	buf.put("   - **Mode 3 (Strict sandbox / shell-less):** Call `agent-rules bundle -json` / `agent-rules read <ref> -json`, loopback UTCP `http://127.0.0.1:" ~ cfg.ipcPort.to!string() ~ "/v1/utcp.json`, Stateless Streamable HTTP MCP `http://127.0.0.1:" ~ cfg.ipcPort.to!string() ~ "/v1/mcp`, or stdio `agent-rules mcp`.\n\n");
	buf.put("3. **Extrapolate your harness's native rule filename & check compatibility:**\n");
	buf.put("   Do NOT expect a file literally named `RULES.md` — map to your harness's native equivalent (`AGENTS.md` for OpenCode/Codex, `CLAUDE.md` for Claude Code, `GEMINI.md` for Antigravity, `.cursor/rules/*.mdc` for Cursor). Search your harness config docs if unsure.\n");
	buf.put("   If your session/harness cannot persist or load layered rules via any of Modes 1–3, **STOP immediately** and output `AGENT-RULES-INCOMPATIBLE: <reason>` instead of silently ignoring layers.\n\n");
	buf.put("4. **Never overwrite user-customized harness rules blindly:**\n");
	buf.put("   Before modifying any harness config file, read it first (`agent-rules harnesses inspect <id>`), preview the non-destructive managed-block diff (`agent-rules harnesses diff <id>`), preserve all custom user rules outside `<!-- agent-rules:begin --> ... <!-- agent-rules:end -->`, and re-read after writing to verify (`agent-rules harnesses apply <id> --yes`, or output the merged snippet for user approval if write permissions are blocked).");
	return buf.data;
}

JSONValue bootstrapResultToJson(const BootstrapResult r)
{
	JSONValue[] orgs;
	foreach (o; r.orgRepos)
		orgs ~= JSONValue(o);
	JSONValue[] initArr;
	foreach (item; r.initializedFiles)
	{
		initArr ~= JSONValue([
			"path": JSONValue(item.path),
			"role": JSONValue(item.role),
			"action": JSONValue(item.action),
		]);
	}
	return JSONValue([
		"outputPath": JSONValue(r.outputPath),
		"codeRoot": JSONValue(r.codeRoot),
		"canonicalRepo": JSONValue(r.canonicalRepo),
		"personalRepo": JSONValue(r.personalRepo),
		"orgRepos": JSONValue(orgs),
		"initializedFiles": JSONValue(initArr),
		"generatedAt": JSONValue(r.generatedAt),
		"byteCount": JSONValue(r.byteCount),
		"content": JSONValue(r.content),
	]);
}

unittest
{
	import std.algorithm.searching : canFind;
	import std.file : mkdirRecurse, readText, rmdirRecurse, tempDir;

	auto root = buildPath(tempDir(), "arm-bootstrap-test");
	if (exists(root))
		rmdirRecurse(root);
	mkdirRecurse(buildPath(root, "github.com", "dev-centr", "agent-rules", ".git"));
	mkdirRecurse(buildPath(root, "github.com", "AMDphreak", "agent-rules", ".git"));
	mkdirRecurse(buildPath(root, "github.com", "freecli", "agent-rules", ".git"));
	scope (exit)
		if (exists(root))
			rmdirRecurse(root);

	RulesConfig cfg;
	cfg.codeRoot = root;
	cfg.rulesRepoPath = buildPath(root, "github.com", "dev-centr", "agent-rules");
	cfg.harnessMdPath = buildPath(root, "harness.md");
	cfg.agentWorkspaceRoot = buildPath(root, "AgentWorkspace");
	cfg.ipcPort = 17355;

	auto r = generateBootstrapDoc(cfg);
	assert(exists(r.outputPath));
	assert(exists(cfg.harnessMdPath));
	assert(exists(buildPath(root, "machine.md")));
	assert(exists(buildPath(root, "always-push-repos.json5")));
	assert(exists(buildPath(cfg.agentWorkspaceRoot, "temp", "scratch")));
	auto htxt = readText(cfg.harnessMdPath);
	assert(htxt.canFind("## Shared (all harnesses on this machine)"));
	assert(htxt.canFind("SIGNED_OFF_BY = pending"));
	auto txt = readText(r.outputPath);
	assert(txt.canFind("dev-centr/agent-rules"));
	assert(txt.canFind("freecli/agent-rules"));
	assert(txt.canFind("AGENT-RULES-INCOMPATIBLE"));
	assert(txt.canFind("machine-files-catalog.md"));

	auto prompt = buildInstallPrompt(cfg, root);
	assert(prompt.canFind("DevCentr's layered agent-rules system"));
	assert(!prompt.canFind("Ryan Johnson"));
	assert(prompt.canFind("Mode 1"));
	assert(prompt.canFind("Mode 2"));
	assert(prompt.canFind("Mode 3"));
	assert(prompt.canFind("harnesses inspect"));
}
