/// Safe non-destructive harness rules inspector, unified diff preview, backup & before/after applier.
module arm.rules_merge;

import std.algorithm.searching : canFind, endsWith;
import std.array : appender, join, replace;
import std.datetime.systime : Clock;
import std.digest.sha : sha256Of, toHexString;
import std.file : exists, isDir, isFile, mkdirRecurse, readText, remove, rename, write;
import std.format : format;
import std.json;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.process : environment;
import std.string : indexOf, splitLines, strip, toLower;

import arm.bootstrap : buildInstallPrompt;
import arm.config : RulesConfig;
import arm.harnesses : HarnessEntry, loadHarnesses;

immutable string AGENT_RULES_BEGIN = "<!-- agent-rules:begin -->";
immutable string AGENT_RULES_END = "<!-- agent-rules:end -->";

struct HarnessRulesInspect
{
	string harness;
	string targetPath;
	string detectedConvention;
	bool existsOnDisk;
	bool readable;
	bool writable;
	bool hasManagedBlock;
	bool hasUserCustomizations;
	string beforeContent;
	string beforeSha256;
	string managedBlockTemplate;
	string[] warnings;
	string error;
}

struct HarnessRulesDiff
{
	HarnessRulesInspect inspect;
	string mode; // "managed-block" | "append" | "replace" | "custom"
	string proposedContent;
	string proposedSha256;
	string unifiedDiff;
	bool changed;
}

struct HarnessRulesApply
{
	bool ok;
	bool dryRun;
	bool verified;
	string harness;
	string targetPath;
	string mode;
	string backupPath;
	string beforeSha256;
	string afterSha256;
	string afterContent;
	string unifiedDiff;
	string error;
	string message;
}

string sha256Hex(string s)
{
	return toHexString(sha256Of(cast(const(ubyte)[]) s)).toLower.idup;
}

/// Inspect a harness's rule file path, read/write permissions, current content, and managed block state.
HarnessRulesInspect inspectHarnessRules(const RulesConfig cfg, string harnessId)
{
	HarnessRulesInspect res;
	res.harness = harnessId;

	auto hs = loadHarnesses(cfg.harnessMdPath, cfg.codeRoot, cfg.rulesRepoPath);
	HarnessEntry matched;
	bool found = false;
	auto want = harnessId.strip.toLower;
	foreach (h; hs)
	{
		if (h.name.toLower == want)
		{
			matched = h;
			found = true;
			break;
		}
	}

	auto home = environment.get("USERPROFILE", environment.get("HOME", ""));
	if (found && matched.alwaysOnRulesPath.length)
	{
		res.targetPath = matched.alwaysOnRulesPath;
		res.detectedConvention = baseName(res.targetPath);
	}
	else if (found && matched.localRulesDir.length)
	{
		auto ext = want == "cursor" ? "00-agent-rules.mdc" : "00-agent-rules.md";
		res.targetPath = buildPath(matched.localRulesDir, ext);
		res.detectedConvention = ext ~ " (local rules dir)";
	}
	else if (home.length)
	{
		if (want == "antigravity" || want == "gemini")
			res.targetPath = buildPath(home, ".gemini", "GEMINI.md");
		else if (want == "claude" || want == "claude-code")
			res.targetPath = buildPath(home, ".claude", "CLAUDE.md");
		else if (want == "codex")
			res.targetPath = buildPath(home, ".codex", "AGENTS.md");
		else if (want == "opencode")
			res.targetPath = buildPath(home, ".config", "opencode", "AGENTS.md");
		else if (want == "cursor")
			res.targetPath = buildPath(home, ".cursor", "rules", "00-agent-rules.mdc");
		else if (want == "windsurf")
			res.targetPath = buildPath(home, ".codeium", "windsurf", "memories", "global_rules.md");
		res.detectedConvention = res.targetPath.length ? baseName(res.targetPath) : "";
	}

	if (!res.targetPath.length)
	{
		res.error = "No target rules surface found for harness '" ~ harnessId ~ "'. Configure ALWAYS_ON_RULES or LOCAL_RULES_DIR in harness.md.";
		return res;
	}

	res.existsOnDisk = exists(res.targetPath) && isFile(res.targetPath);
	if (res.existsOnDisk)
	{
		try
		{
			res.beforeContent = readText(res.targetPath);
			res.readable = true;
			res.beforeSha256 = sha256Hex(res.beforeContent);
		}
		catch (Exception e)
		{
			res.readable = false;
			res.warnings ~= "Cannot read file: " ~ e.msg;
		}
		res.writable = probeFileWritable(res.targetPath);
	}
	else
	{
		res.readable = true; // non-existent is trivially inspectable as empty
		res.writable = probeDirWritable(dirName(res.targetPath));
		if (!exists(dirName(res.targetPath)))
			res.warnings ~= "Parent directory does not exist yet: " ~ dirName(res.targetPath);
	}

	if (!res.writable)
		res.warnings ~= "Write permission unavailable or restricted from current session; preview diff and copy merged text manually.";

	auto bIdx = res.beforeContent.indexOf(AGENT_RULES_BEGIN);
	auto eIdx = res.beforeContent.indexOf(AGENT_RULES_END);
	if (bIdx >= 0 && eIdx > bIdx)
	{
		res.hasManagedBlock = true;
		auto outside = (res.beforeContent[0 .. bIdx] ~ res.beforeContent[eIdx + AGENT_RULES_END.length .. $]).strip;
		res.hasUserCustomizations = outside.length > 0;
	}
	else
	{
		res.hasManagedBlock = false;
		res.hasUserCustomizations = res.beforeContent.strip.length > 0;
	}

	res.managedBlockTemplate = buildManagedBlock(cfg);
	return res;
}

string buildManagedBlock(const RulesConfig cfg)
{
	auto bootstrapPath = buildPath(cfg.codeRoot, "AGENT-BOOTSTRAP.md");
	auto codeCanon = cfg.codeRoot.length ? buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules") : "";
	auto canonRepo = (codeCanon.length && exists(codeCanon)) ? codeCanon : cfg.rulesRepoPath;
	auto canonicalUser = buildPath(canonRepo, "user.md");
	auto canonicalInstall = buildPath(canonRepo, "INSTALL-AGENT.md");
	auto personalDir = buildPath(cfg.codeRoot, "github.com", environment.get("GITHUB_USER", "AMDphreak"), "agent-rules");
	auto personalUser = exists(buildPath(personalDir, "RULES.md")) ? buildPath(personalDir, "RULES.md") : buildPath(personalDir, "user.md");

	auto buf = appender!string();
	buf.put(AGENT_RULES_BEGIN ~ "\n");
	buf.put("## Layered Agent Rules (`dev-centr/agent-rules-manager`)\n\n");
	buf.put("Apply all policy layers in precedence order (Org > Personal = Portable; Project adds repo facts without overriding Org):\n\n");
	buf.put("- Bootstrap map (9 layers & 3 workflow modes): `" ~ bootstrapPath ~ "`\n");
	buf.put("- Canonical portable baseline: `" ~ canonicalUser ~ "` & `" ~ canonicalInstall ~ "`\n");
	buf.put("- Personal fork/overlay (if present): `" ~ personalUser ~ "`\n");
	buf.put("- Org overlay: `$CODE_ROOT/<host>/<owner>/agent-rules/AGENTS.md` | Project: `<repo>/AGENTS.md`\n");
	buf.put("- Machine & Harness state: `" ~ buildPath(cfg.codeRoot, "machine.md") ~ "`, `" ~ cfg.harnessMdPath ~ "`\n\n");
	buf.put("If outside-workspace reads are blocked, run `agent-rules mount --workspace .` (Mode 2) or `agent-rules bundle -json` / UTCP `http://127.0.0.1:"
		~ cfg.ipcPort.to!string() ~ "/v1/utcp.json` / Streamable HTTP MCP `http://127.0.0.1:"
		~ cfg.ipcPort.to!string() ~ "/v1/mcp` (Mode 3).\n");
	buf.put(AGENT_RULES_END);
	return buf.data;
}

import std.conv : to;

/// Non-destructively merge `block` into `before` according to `mode` ("managed-block" | "append" | "replace").
string computeProposedMerge(string before, string block, string mode)
{
	auto m = mode.length ? mode.toLower : "managed-block";
	string sep = before.canFind("\r\n") ? "\r\n" : "\n";
	string normBlock = block.replace("\r\n", "\n").replace("\n", sep);

	if (m == "replace")
		return normBlock ~ sep;

	if (m == "append")
	{
		auto trimmed = before;
		if (!trimmed.strip.length)
			return normBlock ~ sep;
		if (!trimmed.endsWith("\n"))
			trimmed ~= sep;
		return trimmed ~ sep ~ normBlock ~ sep;
	}

	// Default: "managed-block" (replace ONLY span between markers if present, else append preserving user prose)
	auto bIdx = before.indexOf(AGENT_RULES_BEGIN);
	auto eIdx = before.indexOf(AGENT_RULES_END);
	if (bIdx >= 0 && eIdx > bIdx)
	{
		auto prefix = before[0 .. bIdx];
		auto suffix = before[eIdx + AGENT_RULES_END.length .. $];
		auto merged = prefix ~ normBlock ~ suffix;
		if (!merged.endsWith("\n"))
			merged ~= sep;
		return merged;
	}

	if (!before.strip.length)
		return normBlock ~ sep;
	auto base = before;
	if (!base.endsWith("\n"))
		base ~= sep;
	return base ~ sep ~ normBlock ~ sep;
}

/// Preview non-destructive merge and compute a line-by-line unified diff.
HarnessRulesDiff diffHarnessRules(const RulesConfig cfg, string harnessId, string mode = "managed-block", string customContent = "")
{
	HarnessRulesDiff d;
	d.inspect = inspectHarnessRules(cfg, harnessId);
	d.mode = customContent.length ? "custom" : (mode.length ? mode.toLower : "managed-block");

	if (d.inspect.error.length)
		return d;

	if (customContent.length)
	{
		d.proposedContent = customContent;
	}
	else
	{
		auto block = d.inspect.managedBlockTemplate.length ? d.inspect.managedBlockTemplate : buildManagedBlock(cfg);
		d.proposedContent = computeProposedMerge(d.inspect.beforeContent, block, d.mode);
	}
	d.proposedSha256 = sha256Hex(d.proposedContent);
	d.changed = d.proposedContent != d.inspect.beforeContent;
	d.unifiedDiff = computeUnifiedDiff(d.inspect.targetPath, d.inspect.beforeContent, d.proposedContent);
	return d;
}

/// Safely apply merged rules after `--yes` confirmation: re-reads before, saves backup, writes atomically UTF-8, re-reads after.
HarnessRulesApply applyHarnessRules(const RulesConfig cfg, string harnessId, string mode = "managed-block", string customContent = "", bool confirmYes = false)
{
	HarnessRulesApply res;
	res.harness = harnessId;
	res.mode = customContent.length ? "custom" : (mode.length ? mode.toLower : "managed-block");

	auto d = diffHarnessRules(cfg, harnessId, mode, customContent);
	res.targetPath = d.inspect.targetPath;
	res.beforeSha256 = d.inspect.beforeSha256;
	res.unifiedDiff = d.unifiedDiff;

	if (d.inspect.error.length)
	{
		res.ok = false;
		res.error = d.inspect.error;
		res.message = res.error;
		return res;
	}
	if (!confirmYes)
	{
		res.ok = false;
		res.dryRun = true;
		res.message = d.changed
			? "Preview only. Pass --yes (or confirm in GUI) to back up and apply changes."
			: "Target file is already up to date (no changes needed).";
		return res;
	}
	if (!d.inspect.writable)
	{
		res.ok = false;
		res.error = "Target file is not writable in this session: " ~ d.inspect.targetPath ~ ". Use the preview/copy output manually.";
		res.message = res.error;
		return res;
	}

	if (!d.changed)
	{
		res.ok = true;
		res.verified = true;
		res.afterSha256 = d.inspect.beforeSha256;
		res.afterContent = d.inspect.beforeContent;
		res.message = "Already matches proposed rules; no disk write required.";
		return res;
	}

	try
	{
		// Write backup before mutating existing file
		if (d.inspect.existsOnDisk)
		{
			auto dt = Clock.currTime;
			auto stamp = format("%04d%02d%02d-%02d%02d%02d", dt.year, cast(int) dt.month, dt.day, dt.hour, dt.minute, dt.second);
			auto bDir = buildPath(localBackupsRoot(), harnessId.toLower);
			mkdirRecurse(bDir);
			res.backupPath = buildPath(bDir, stamp ~ "-" ~ baseName(d.inspect.targetPath));
			write(res.backupPath, d.inspect.beforeContent);
		}

		mkdirRecurse(dirName(d.inspect.targetPath));
		auto tmp = d.inspect.targetPath ~ ".arm-tmp";
		write(tmp, d.proposedContent);
		rename(tmp, d.inspect.targetPath);

		// Mandatory after-write readback verification
		res.afterContent = readText(d.inspect.targetPath);
		res.afterSha256 = sha256Hex(res.afterContent);
		res.verified = res.afterSha256 == d.proposedSha256;
		res.ok = res.verified;
		res.message = res.verified
			? "Applied safely and verified on-disk readback."
			: "Write completed but after-read SHA mismatch detected!";
	}
	catch (Exception e)
	{
		res.ok = false;
		res.error = "Failed writing harness rule file: " ~ e.msg;
		res.message = res.error;
	}
	return res;
}

/// Compute a readable unified line diff between `beforeText` and `afterText`.
string computeUnifiedDiff(string path, string beforeText, string afterText)
{
	if (beforeText == afterText)
		return "";

	auto a = splitLinesNormalized(beforeText);
	auto b = splitLinesNormalized(afterText);
	immutable size_t m = a.length;
	immutable size_t n = b.length;

	// For very large files, fall back cleanly to prefix/suffix diff summary without huge O(mn) matrix.
	if (m * n > 2_500_000)
	{
		auto buf = appender!string();
		buf.put("--- a/" ~ baseName(path) ~ "\n+++ b/" ~ baseName(path) ~ "\n@@ large diff summary @@\n");
		buf.put("-(" ~ m.to!string() ~ " lines)\n+(" ~ n.to!string() ~ " lines)\n");
		return buf.data;
	}

	auto dp = new size_t[(m + 1) * (n + 1)];
	size_t idx(size_t i, size_t j) { return i * (n + 1) + j; }

	foreach_reverse (i; 0 .. m)
	{
		foreach_reverse (j; 0 .. n)
		{
			if (a[i] == b[j])
				dp[idx(i, j)] = dp[idx(i + 1, j + 1)] + 1;
			else
			{
				auto down = dp[idx(i + 1, j)];
				auto right = dp[idx(i, j + 1)];
				dp[idx(i, j)] = down >= right ? down : right;
			}
		}
	}

	struct DiffOp { char kind; string line; size_t oldLine; size_t newLine; }
	DiffOp[] ops;
	size_t i = 0, j = 0;
	while (i < m && j < n)
	{
		if (a[i] == b[j])
		{
			ops ~= DiffOp(' ', a[i], i + 1, j + 1);
			i++; j++;
		}
		else if (dp[idx(i + 1, j)] >= dp[idx(i, j + 1)])
		{
			ops ~= DiffOp('-', a[i], i + 1, j + 1);
			i++;
		}
		else
		{
			ops ~= DiffOp('+', b[j], i + 1, j + 1);
			j++;
		}
	}
	while (i < m) { ops ~= DiffOp('-', a[i], i + 1, j + 1); i++; }
	while (j < n) { ops ~= DiffOp('+', b[j], i + 1, j + 1); j++; }

	auto buf = appender!string();
	buf.put("--- a/" ~ baseName(path) ~ "\n");
	buf.put("+++ b/" ~ baseName(path) ~ "\n");

	enum ctx = 3;
	size_t k = 0;
	while (k < ops.length)
	{
		while (k < ops.length && ops[k].kind == ' ')
			k++;
		if (k >= ops.length)
			break;
		size_t hStart = k > ctx ? k - ctx : 0;
		size_t lastChange = k;
		size_t scan = k;
		while (scan < ops.length)
		{
			if (ops[scan].kind != ' ')
				lastChange = scan;
			else if (scan - lastChange > ctx * 2)
				break;
			scan++;
		}
		size_t hEnd = lastChange + ctx + 1;
		if (hEnd > ops.length)
			hEnd = ops.length;

		size_t oldStart = ops[hStart].oldLine;
		size_t newStart = ops[hStart].newLine;
		size_t oldCnt = 0, newCnt = 0;
		foreach (ref op; ops[hStart .. hEnd])
		{
			if (op.kind != '+') oldCnt++;
			if (op.kind != '-') newCnt++;
		}
		buf.put("@@ -" ~ oldStart.to!string() ~ "," ~ oldCnt.to!string() ~ " +" ~ newStart.to!string() ~ "," ~ newCnt.to!string() ~ " @@\n");
		foreach (ref op; ops[hStart .. hEnd])
			buf.put(op.kind ~ op.line ~ "\n");
		k = hEnd;
	}
	return buf.data;
}

private string[] splitLinesNormalized(string s)
{
	if (!s.length)
		return null;
	return s.replace("\r\n", "\n").splitLines();
}

private string localBackupsRoot()
{
	auto ov = environment.get("AGENT_RULES_STATE_DIR", "");
	if (ov.length)
		return buildPath(ov, "backups");
	version (Windows)
	{
		auto local = environment.get("LOCALAPPDATA", environment.get("USERPROFILE", "."));
		return buildPath(local, "DevCentr", "AgentRulesManager", "backups");
	}
	else
	{
		auto xdg = environment.get("XDG_STATE_HOME", "");
		if (xdg.length)
			return buildPath(xdg, "agent-rules-manager", "backups");
		return buildPath(environment.get("HOME", "."), ".local", "state", "agent-rules-manager", "backups");
	}
}

private bool probeFileWritable(string p)
{
	import std.stdio : File;
	try
	{
		auto f = File(p, "ab");
		f.close();
		return true;
	}
	catch (Exception)
	{
		return false;
	}
}

private bool probeDirWritable(string dir)
{
	try
	{
		if (!exists(dir))
		{
			auto parent = dirName(dir);
			if (parent.length && parent != dir)
				return probeDirWritable(parent);
			return false;
		}
		if (!isDir(dir))
			return false;
		auto probe = buildPath(dir, ".arm-write-probe.tmp");
		write(probe, "1");
		remove(probe);
		return true;
	}
	catch (Exception)
	{
		return false;
	}
}

JSONValue inspectToJson(const HarnessRulesInspect r)
{
	JSONValue[] warns;
	foreach (w; r.warnings)
		warns ~= JSONValue(w);
	return JSONValue([
		"harness": JSONValue(r.harness),
		"targetPath": JSONValue(r.targetPath),
		"detectedConvention": JSONValue(r.detectedConvention),
		"exists": JSONValue(r.existsOnDisk),
		"readable": JSONValue(r.readable),
		"writable": JSONValue(r.writable),
		"hasManagedBlock": JSONValue(r.hasManagedBlock),
		"hasUserCustomizations": JSONValue(r.hasUserCustomizations),
		"beforeContent": JSONValue(r.beforeContent),
		"beforeSha256": JSONValue(r.beforeSha256),
		"managedBlockTemplate": JSONValue(r.managedBlockTemplate),
		"warnings": JSONValue(warns),
		"error": JSONValue(r.error),
	]);
}

JSONValue diffToJson(const HarnessRulesDiff d)
{
	auto j = inspectToJson(d.inspect);
	j["mode"] = d.mode;
	j["proposedContent"] = d.proposedContent;
	j["proposedSha256"] = d.proposedSha256;
	j["unifiedDiff"] = d.unifiedDiff;
	j["changed"] = d.changed;
	return j;
}

JSONValue applyToJson(const HarnessRulesApply a)
{
	return JSONValue([
		"ok": JSONValue(a.ok),
		"dryRun": JSONValue(a.dryRun),
		"verified": JSONValue(a.verified),
		"harness": JSONValue(a.harness),
		"targetPath": JSONValue(a.targetPath),
		"mode": JSONValue(a.mode),
		"backupPath": JSONValue(a.backupPath),
		"beforeSha256": JSONValue(a.beforeSha256),
		"afterSha256": JSONValue(a.afterSha256),
		"afterContent": JSONValue(a.afterContent),
		"unifiedDiff": JSONValue(a.unifiedDiff),
		"error": JSONValue(a.error),
		"message": JSONValue(a.message),
	]);
}

unittest
{
	import std.file : rmdirRecurse, tempDir;

	auto tmp = buildPath(tempDir(), "arm-rules-merge-test");
	if (exists(tmp))
		rmdirRecurse(tmp);
	mkdirRecurse(tmp);
	environment["AGENT_RULES_STATE_DIR"] = buildPath(tmp, "state");
	scope (exit)
	{
		environment.remove("AGENT_RULES_STATE_DIR");
		if (exists(tmp))
			rmdirRecurse(tmp);
	}

	auto target = buildPath(tmp, "AGENTS.md");
	write(target, "# Custom User Rules\nAlways keep my custom rule.\n");
	auto hMd = buildPath(tmp, "harness.md");
	write(hMd, "```text\nHARNESS_NAME = opencode\nALWAYS_ON_RULES = " ~ target ~ "\n```\n");

	RulesConfig cfg;
	cfg.codeRoot = tmp;
	cfg.rulesRepoPath = buildPath(tmp, "github.com", "dev-centr", "agent-rules");
	cfg.harnessMdPath = hMd;
	cfg.ipcPort = 17355;

	auto dry = applyHarnessRules(cfg, "opencode", "managed-block", "", false);
	assert(!dry.ok && dry.dryRun);

	auto applied = applyHarnessRules(cfg, "opencode", "managed-block", "", true);
	assert(applied.ok && applied.verified);
	assert(applied.afterContent.canFind("Always keep my custom rule."));
	assert(applied.afterContent.canFind(AGENT_RULES_BEGIN));
	assert(exists(applied.backupPath));

	// Second apply should detect no diff needed
	auto noop = applyHarnessRules(cfg, "opencode", "managed-block", "", true);
	assert(noop.ok && !diffHarnessRules(cfg, "opencode", "managed-block").changed);
}
