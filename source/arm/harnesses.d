/// Multi-harness config parser ($CODE_ROOT/harness.md), on-disk discovery, and stamp updater.
module arm.harnesses;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : replace, split;
import std.conv : to;
import std.file : dirEntries, exists, isDir, isFile, mkdirRecurse, readText, SpanMode, write;
import std.json;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.process : environment;
import std.string : indexOf, splitLines, strip, toLower;

import arm.model : expandUserPath, normSlashes, runGit;

struct RuleFileRef
{
	string name;
	string path;
	string kind; // "always-on" | "local-rule" | "harness-md"
	bool existsOnDisk;
}

struct HarnessEntry
{
	string name;
	string[] harnessNames;
	string signedOffBy;
	bool configuredInHarnessMd;
	bool isPrimaryBlock;
	string alwaysOnRulesRaw;
	string alwaysOnRulesPath;
	bool alwaysOnRulesExists;
	string localRulesDirRaw;
	string localRulesDir;
	bool localRulesDirExists;
	RuleFileRef[] ruleFiles;
	string skillsDiscoveryRootRaw;
	string skillsDiscoveryRoot;
	bool skillsDiscoveryRootExists;
	string[] skillsExcluded;
	string skillsInstall;
	string chatFileLinks;
	string syncedSha;
	string syncedLabel;
	string syncedAt;
	string driftState = "unknown"; // "in-sync" | "behind" | "ahead-or-diverged" | "unconfigured" | "unknown"
	int commitsBehind;
	string[string] rawFields;
}

/// Parse `$CODE_ROOT/harness.md` and merge known on-disk harness directories.
HarnessEntry[] loadHarnesses(string harnessMdPath, string codeRoot, string canonicalRepoPath)
{
	HarnessEntry[] parsed;
	if (exists(harnessMdPath) && isFile(harnessMdPath))
		parsed = parseHarnessMd(readText(harnessMdPath));

	string canonicalHead;
	if (canonicalRepoPath.length && exists(buildPath(canonicalRepoPath, ".git")))
	{
		auto r = runGit(canonicalRepoPath, ["rev-parse", "HEAD"]);
		if (r.status == 0)
			canonicalHead = r.output.strip;
	}

	// Also detect known harnesses present on disk if not yet listed in harness.md
	bool[string] seenNames;
	foreach (ref h; parsed)
	{
		seenNames[h.name.toLower] = true;
		enrichHarness(h, codeRoot, canonicalRepoPath, canonicalHead);
	}

	foreach (cand; knownDiskHarnesses())
	{
		auto low = cand.name.toLower;
		if (low in seenNames)
			continue;
		if (!cand.probePath.length || !exists(cand.probePath))
			continue;
		HarnessEntry h;
		h.name = cand.name;
		h.configuredInHarnessMd = false;
		h.alwaysOnRulesRaw = cand.alwaysOn;
		h.localRulesDirRaw = cand.localRules;
		h.skillsDiscoveryRootRaw = cand.skillsRoot;
		h.skillsInstall = "junction";
		enrichHarness(h, codeRoot, canonicalRepoPath, canonicalHead);
		parsed ~= h;
		seenNames[low] = true;
	}

	return parsed;
}

private struct KnownHarnessProbe
{
	string name;
	string probePath;
	string alwaysOn;
	string localRules;
	string skillsRoot;
}

private KnownHarnessProbe[] knownDiskHarnesses()
{
	auto home = environment.get("USERPROFILE", environment.get("HOME", ""));
	if (!home.length)
		return null;
	return [
		KnownHarnessProbe("cursor", buildPath(home, ".cursor"), "", buildPath(home, ".cursor", "rules"), buildPath(home, ".cursor", "skills")),
		KnownHarnessProbe("antigravity", buildPath(home, ".gemini"), buildPath(home, ".gemini", "GEMINI.md"), buildPath(home, ".gemini", "config", "plugins", "agent-rules-local", "rules"), buildPath(home, ".gemini", "config", "skills")),
		KnownHarnessProbe("claude-code", buildPath(home, ".claude"), buildPath(home, ".claude", "CLAUDE.md"), buildPath(home, ".claude", "rules"), buildPath(home, ".claude", "skills")),
		KnownHarnessProbe("codex", buildPath(home, ".codex"), buildPath(home, ".codex", "AGENTS.md"), "", buildPath(home, ".codex", "skills")),
		KnownHarnessProbe("opencode", buildPath(home, ".config", "opencode"), buildPath(home, ".config", "opencode", "AGENTS.md"), "", buildPath(home, ".config", "opencode", "skills")),
		KnownHarnessProbe("grok-bot", buildPath(home, ".grok"), "", "", buildPath(home, ".grok", "skills")),
	];
}

private void enrichHarness(ref HarnessEntry h, string codeRoot, string canonicalRepoPath, string canonicalHead)
{
	h.alwaysOnRulesPath = looksLikePath(h.alwaysOnRulesRaw)
		? expandUserPath(h.alwaysOnRulesRaw, codeRoot, canonicalRepoPath)
		: "";
	h.alwaysOnRulesExists = h.alwaysOnRulesPath.length > 0 && exists(h.alwaysOnRulesPath) && isFile(h.alwaysOnRulesPath);

	h.localRulesDir = expandUserPath(h.localRulesDirRaw, codeRoot, canonicalRepoPath);
	h.localRulesDirExists = h.localRulesDir.length > 0 && exists(h.localRulesDir) && isDir(h.localRulesDir);

	h.skillsDiscoveryRoot = expandUserPath(h.skillsDiscoveryRootRaw, codeRoot, canonicalRepoPath);
	h.skillsDiscoveryRootExists = h.skillsDiscoveryRoot.length > 0 && exists(h.skillsDiscoveryRoot) && isDir(h.skillsDiscoveryRoot);

	// Collect directly accessible rule files for this harness
	h.ruleFiles = null;
	if (h.alwaysOnRulesPath.length)
		h.ruleFiles ~= RuleFileRef(baseName(h.alwaysOnRulesPath), h.alwaysOnRulesPath, "always-on", h.alwaysOnRulesExists);
	if (h.localRulesDirExists)
	{
		try
		{
			RuleFileRef[] locals;
			foreach (entry; dirEntries(h.localRulesDir, SpanMode.shallow))
			{
				if (!entry.isFile)
					continue;
				auto bn = baseName(entry.name);
				auto low = bn.toLower;
				if (low.endsWith(".md") || low.endsWith(".mdc") || low.endsWith(".rules") || low.endsWith(".txt"))
					locals ~= RuleFileRef(bn, entry.name, "local-rule", true);
			}
			locals.sort!((a, b) => a.name.toLower < b.name.toLower);
			h.ruleFiles ~= locals;
		}
		catch (Exception)
		{
		}
	}

	if (!h.configuredInHarnessMd)
	{
		h.driftState = "unconfigured";
		h.commitsBehind = -1;
		return;
	}
	if (!canonicalHead.length || !h.syncedSha.length)
	{
		h.driftState = "unknown";
		h.commitsBehind = -1;
		return;
	}
	if (h.syncedSha.toLower == canonicalHead.toLower)
	{
		h.driftState = "in-sync";
		h.commitsBehind = 0;
		return;
	}
	auto cnt = runGit(canonicalRepoPath, ["rev-list", "--count", h.syncedSha ~ ".." ~ canonicalHead]);
	if (cnt.status == 0)
	{
		try
		{
			auto n = cnt.output.strip.to!int;
			h.commitsBehind = n;
			h.driftState = n > 0 ? "behind" : "ahead-or-diverged";
			return;
		}
		catch (Exception)
		{
		}
	}
	h.driftState = "behind";
	h.commitsBehind = -1;
}

private bool looksLikePath(string raw)
{
	auto s = raw.strip;
	if (!s.length)
		return false;
	return s.canFind("\\") || s.canFind("/") || s.startsWith("~") || s.startsWith("%") || s.startsWith("$");
}

/// Parse `$CODE_ROOT/harness.md` fenced code blocks (explicit `## Harness: <name>` sections + legacy top-level block).
/// Blocks under `## Shared` are workstation-wide settings and are skipped as harness entries.
HarnessEntry[] parseHarnessMd(string text)
{
	HarnessEntry[] entries;
	HarnessEntry cur;
	bool hasCur = false;
	string pendingSectionName = "";
	bool inSharedSection = false;
	bool inFence = false;
	bool isFirstBlock = true;

	void finishCur()
	{
		if (!hasCur)
			return;
		if (!cur.name.length && cur.harnessNames.length)
			cur.name = cur.harnessNames[0];
		if (!cur.name.length)
			cur.name = pendingSectionName.length ? pendingSectionName : "default";
		if (!cur.harnessNames.length && cur.name.length)
			cur.harnessNames = [cur.name];
		cur.configuredInHarnessMd = true;
		entries ~= cur;
		cur = HarnessEntry.init;
		hasCur = false;
	}

	foreach (rawLine; text.splitLines())
	{
		auto line = rawLine.strip;
		if (!inFence && line.toLower.startsWith("## shared"))
		{
			finishCur();
			inSharedSection = true;
			pendingSectionName = "";
			continue;
		}
		if (!inFence && line.startsWith("## Harness:"))
		{
			finishCur();
			inSharedSection = false;
			pendingSectionName = line[11 .. $].strip;
			continue;
		}
		if (!inFence && line.startsWith("## "))
		{
			finishCur();
			inSharedSection = false;
			pendingSectionName = "";
			continue;
		}
		if (line.startsWith("```"))
		{
			if (inSharedSection)
			{
				inFence = !inFence;
				continue;
			}
			if (!inFence)
			{
				inFence = true;
				hasCur = true;
				cur = HarnessEntry.init;
				cur.isPrimaryBlock = isFirstBlock && !pendingSectionName.length;
				if (pendingSectionName.length)
					cur.name = pendingSectionName;
				isFirstBlock = false;
			}
			else
			{
				inFence = false;
				finishCur();
				pendingSectionName = "";
			}
			continue;
		}
		if (inSharedSection || !inFence || !line.length || line.startsWith("#"))
			continue;

		auto eq = line.indexOf('=');
		if (eq <= 0)
			continue;
		auto k = line[0 .. eq].strip;
		auto v = line[eq + 1 .. $].strip;
		cur.rawFields[k] = v;

		switch (k)
		{
		case "HARNESS_NAME":
			cur.name = v;
			break;
		case "HARNESS_NAMES":
			cur.harnessNames = null;
			foreach (part; v.split(","))
			{
				auto s = part.strip;
				if (s.length)
					cur.harnessNames ~= s;
			}
			if (!cur.name.length && cur.harnessNames.length)
				cur.name = cur.harnessNames[0];
			break;
		case "SIGNED_OFF_BY":
			cur.signedOffBy = v;
			break;
		case "ALWAYS_ON_RULES":
			cur.alwaysOnRulesRaw = v;
			break;
		case "LOCAL_RULES_DIR":
			cur.localRulesDirRaw = v;
			break;
		case "SKILLS_DISCOVERY_ROOT":
			cur.skillsDiscoveryRootRaw = v;
			break;
		case "SKILLS_EXCLUDED":
			foreach (part; v.split(","))
			{
				auto s = part.strip;
				if (s.length)
					cur.skillsExcluded ~= s;
			}
			break;
		case "SKILLS_INSTALL":
			cur.skillsInstall = v;
			break;
		case "CHAT_FILE_LINKS":
			cur.chatFileLinks = v;
			break;
		case "AGENT_RULES_SYNCED_SHA":
			cur.syncedSha = v;
			break;
		case "AGENT_RULES_SYNCED_LABEL":
			cur.syncedLabel = v;
			break;
		case "AGENT_RULES_SYNCED_AT":
			cur.syncedAt = v;
			break;
		default:
			break;
		}
	}
	finishCur();
	return entries;
}

/// Atomically stamp `AGENT_RULES_SYNCED_SHA`, `AGENT_RULES_SYNCED_LABEL`, `AGENT_RULES_SYNCED_AT`
/// for ONLY `targetHarness` inside `harnessMdPath`, leaving all other sections intact.
bool stampHarnessMd(string harnessMdPath, string targetHarness, string sha, string label, string dateIso)
{
	if (!exists(harnessMdPath) || !isFile(harnessMdPath))
		return false;
	auto raw = readText(harnessMdPath);
	bool hasCrLf = raw.canFind("\r\n");
	auto lines = raw.splitLines();

	bool inFence = false;
	bool inSharedSection = false;
	string sectionName = "";
	int blockStart = -1;
	int matchStart = -1;
	int matchEnd = -1;

	for (int i = 0; i < cast(int) lines.length; i++)
	{
		auto t = lines[i].strip;
		if (!inFence && t.toLower.startsWith("## shared"))
		{
			inSharedSection = true;
			sectionName = "";
			continue;
		}
		if (!inFence && t.startsWith("## Harness:"))
		{
			inSharedSection = false;
			sectionName = t[11 .. $].strip;
			continue;
		}
		if (!inFence && t.startsWith("## "))
		{
			inSharedSection = false;
			sectionName = "";
			continue;
		}
		if (t.startsWith("```"))
		{
			if (inSharedSection)
			{
				inFence = !inFence;
				continue;
			}
			if (!inFence)
			{
				inFence = true;
				blockStart = i;
			}
			else
			{
				// Inspect this block for sectionName, HARNESS_NAME, or HARNESS_NAMES match
				string[] foundNames;
				if (sectionName.length)
					foundNames ~= sectionName;
				foreach (j; blockStart + 1 .. i)
				{
					auto ln = lines[j].strip;
					auto eq = ln.indexOf('=');
					if (eq <= 0)
						continue;
					auto key = ln[0 .. eq].strip;
					auto val = ln[eq + 1 .. $].strip;
					if (key == "HARNESS_NAME" && val.length)
						foundNames ~= val;
					else if (key == "HARNESS_NAMES" && val.length)
					{
						foreach (part; val.split(","))
						{
							auto s = part.strip;
							if (s.length)
								foundNames ~= s;
						}
					}
				}
				bool matched = false;
				foreach (fn; foundNames)
				{
					if (fn.toLower == targetHarness.toLower)
					{
						matched = true;
						break;
					}
				}
				if (matched)
				{
					matchStart = blockStart;
					matchEnd = i;
					break;
				}
				inFence = false;
				sectionName = "";
			}
		}
	}

	if (matchStart < 0 || matchEnd <= matchStart)
		return false;

	bool setSha = false;
	bool setLabel = false;
	bool setAt = false;
	string[] outLines;

	for (int i = 0; i < cast(int) lines.length; i++)
	{
		if (i > matchStart && i < matchEnd)
		{
			auto ln = lines[i].strip;
			auto eq = ln.indexOf('=');
			if (eq > 0)
			{
				auto key = ln[0 .. eq].strip;
				if (key == "AGENT_RULES_SYNCED_SHA")
				{
					outLines ~= "AGENT_RULES_SYNCED_SHA = " ~ sha;
					setSha = true;
					continue;
				}
				if (key == "AGENT_RULES_SYNCED_LABEL")
				{
					outLines ~= "AGENT_RULES_SYNCED_LABEL = " ~ label;
					setLabel = true;
					continue;
				}
				if (key == "AGENT_RULES_SYNCED_AT")
				{
					outLines ~= "AGENT_RULES_SYNCED_AT = " ~ dateIso;
					setAt = true;
					continue;
				}
			}
		}
		if (i == matchEnd)
		{
			if (!setSha)
				outLines ~= "AGENT_RULES_SYNCED_SHA = " ~ sha;
			if (!setLabel)
				outLines ~= "AGENT_RULES_SYNCED_LABEL = " ~ label;
			if (!setAt)
				outLines ~= "AGENT_RULES_SYNCED_AT = " ~ dateIso;
		}
		outLines ~= lines[i];
	}

	auto sep = hasCrLf ? "\r\n" : "\n";
	import std.array : join;
	auto result = outLines.join(sep);
	if (raw.endsWith("\n") && !result.endsWith("\n"))
		result ~= sep;
	write(harnessMdPath, result);
	return true;
}

/// Deterministically render a canonical `$CODE_ROOT/harness.md` (`## Shared` + explicit `## Harness: <slug>` blocks).
string renderInitialHarnessMd(string codeRoot, string agentWorkspaceRoot = "")
{
	import std.array : appender;

	auto wsRoot = agentWorkspaceRoot.length ? agentWorkspaceRoot : "%LOCALAPPDATA%\\AgentWorkspace";
	auto buf = appender!string();
	buf.put("# harness.md (machine-local; do not commit)\n\n");
	buf.put("## Shared (all harnesses on this machine)\n\n");
	buf.put("```text\n");
	buf.put("AGENT_WORKSPACE_ROOT = " ~ wsRoot ~ "\n");
	buf.put("AGENT_WORKSPACE_LINK = %USERPROFILE%\\AgentWorkspace\n");
	buf.put("AGENT_TEMP_ROOT = %AGENT_WORKSPACE_ROOT%\\temp\n");
	buf.put("AGENT_UTILITIES_ROOT = %AGENT_WORKSPACE_ROOT%\\utilities\n\n");
	buf.put("HIVE_WATCH_STATUS = $CODE_ROOT/hive-watch.status.json\n");
	buf.put("HIVE_WATCH_REPO = $CODE_ROOT/github.com/dev-centr/hive-watch\n");
	buf.put("```\n");

	size_t emitted = 0;
	foreach (cand; knownDiskHarnesses())
	{
		if (!cand.probePath.length || !exists(cand.probePath))
			continue;
		buf.put(renderHarnessStubBlock(cand));
		emitted++;
	}
	if (emitted == 0)
	{
		buf.put("\n## Harness: default\n\n```text\n");
		buf.put("HARNESS_NAME = default\n");
		buf.put("SIGNED_OFF_BY = pending\n\n");
		buf.put("ALWAYS_ON_RULES =\n");
		buf.put("SKILLS_DISCOVERY_ROOT =\n");
		buf.put("LOCAL_RULES_DIR =\n");
		buf.put("SKILLS_INSTALL = junction\n\n");
		buf.put("AGENT_RULES_SYNCED_SHA =\n");
		buf.put("AGENT_RULES_SYNCED_LABEL =\n");
		buf.put("AGENT_RULES_SYNCED_AT =\n");
		buf.put("```\n");
	}
	return buf.data;
}

private string renderHarnessStubBlock(KnownHarnessProbe cand)
{
	import std.array : appender;

	auto buf = appender!string();
	buf.put("\n## Harness: " ~ cand.name ~ "\n\n```text\n");
	buf.put("HARNESS_NAME = " ~ cand.name ~ "\n");
	buf.put("SIGNED_OFF_BY = pending\n\n");
	buf.put("# Detected on disk: " ~ cand.probePath ~ "\n");
	buf.put("ALWAYS_ON_RULES = " ~ cand.alwaysOn ~ "\n");
	buf.put("SKILLS_DISCOVERY_ROOT = " ~ cand.skillsRoot ~ "\n");
	buf.put("LOCAL_RULES_DIR = " ~ cand.localRules ~ "\n");
	buf.put("SKILLS_INSTALL = junction\n\n");
	buf.put("AGENT_RULES_SYNCED_SHA =\n");
	buf.put("AGENT_RULES_SYNCED_LABEL =\n");
	buf.put("AGENT_RULES_SYNCED_AT =\n");
	buf.put("```\n");
	return buf.data;
}

/// Append `## Harness: <slug>` stubs (`SIGNED_OFF_BY = pending`) for harnesses detected on disk but missing from `harness.md`.
/// Never modifies or overwrites any existing section.
bool appendMissingHarnessStubs(string harnessMdPath, out string[] addedHarnesses)
{
	if (!exists(harnessMdPath) || !isFile(harnessMdPath))
		return false;
	auto raw = readText(harnessMdPath);
	auto existing = parseHarnessMd(raw);
	bool[string] seen;
	foreach (h; existing)
	{
		seen[h.name.toLower] = true;
		foreach (n; h.harnessNames)
			seen[n.toLower] = true;
	}

	import std.array : appender;
	auto additions = appender!string();
	foreach (cand; knownDiskHarnesses())
	{
		if (!cand.probePath.length || !exists(cand.probePath))
			continue;
		if (cand.name.toLower in seen)
			continue;
		additions.put(renderHarnessStubBlock(cand));
		addedHarnesses ~= cand.name;
		seen[cand.name.toLower] = true;
	}
	if (!addedHarnesses.length)
		return false;
	auto sep = raw.endsWith("\n") ? "" : "\n";
	write(harnessMdPath, raw ~ sep ~ additions.data);
	return true;
}

JSONValue harnessToJson(const HarnessEntry h)
{
	JSONValue[] excl;
	foreach (s; h.skillsExcluded)
		excl ~= JSONValue(s);
	JSONValue[] names;
	foreach (n; h.harnessNames)
		names ~= JSONValue(n);
	JSONValue[] rfiles;
	foreach (rf; h.ruleFiles)
	{
		rfiles ~= JSONValue([
			"name": JSONValue(rf.name),
			"path": JSONValue(rf.path),
			"kind": JSONValue(rf.kind),
			"exists": JSONValue(rf.existsOnDisk),
		]);
	}
	return JSONValue([
		"name": JSONValue(h.name),
		"harnessNames": JSONValue(names),
		"signedOffBy": JSONValue(h.signedOffBy),
		"configuredInHarnessMd": JSONValue(h.configuredInHarnessMd),
		"isPrimaryBlock": JSONValue(h.isPrimaryBlock),
		"alwaysOnRulesRaw": JSONValue(h.alwaysOnRulesRaw),
		"alwaysOnRulesPath": JSONValue(h.alwaysOnRulesPath),
		"alwaysOnRulesExists": JSONValue(h.alwaysOnRulesExists),
		"localRulesDirRaw": JSONValue(h.localRulesDirRaw),
		"localRulesDir": JSONValue(h.localRulesDir),
		"localRulesDirExists": JSONValue(h.localRulesDirExists),
		"ruleFiles": JSONValue(rfiles),
		"skillsDiscoveryRootRaw": JSONValue(h.skillsDiscoveryRootRaw),
		"skillsDiscoveryRoot": JSONValue(h.skillsDiscoveryRoot),
		"skillsDiscoveryRootExists": JSONValue(h.skillsDiscoveryRootExists),
		"skillsExcluded": JSONValue(excl),
		"skillsInstall": JSONValue(h.skillsInstall),
		"chatFileLinks": JSONValue(h.chatFileLinks),
		"syncedSha": JSONValue(h.syncedSha),
		"syncedLabel": JSONValue(h.syncedLabel),
		"syncedAt": JSONValue(h.syncedAt),
		"driftState": JSONValue(h.driftState),
		"commitsBehind": JSONValue(h.commitsBehind),
	]);
}

JSONValue harnessesToJson(const HarnessEntry[] list)
{
	JSONValue[] arr;
	foreach (h; list)
		arr ~= harnessToJson(h);
	return JSONValue(arr);
}

unittest
{
	import std.file : rmdirRecurse, tempDir;

	string sample = "# harness.md\n\n## Shared (all harnesses on this machine)\n\n```text\nAGENT_WORKSPACE_ROOT = C:\\Users\\test\\AgentWorkspace\n```\n\n## Harness: cursor\n\n```text\nHARNESS_NAMES = cursor, cursor-cli\nSIGNED_OFF_BY = cursor (2026-12-31)\nSKILLS_DISCOVERY_ROOT = C:\\Users\\test\\.cursor\\skills\nAGENT_RULES_SYNCED_SHA = 111\nAGENT_RULES_SYNCED_LABEL = skills-set/2026.12.09\nAGENT_RULES_SYNCED_AT = 2026-12-12\n```\n\n## Harness: antigravity\n\n```text\nHARNESS_NAME = antigravity\nSIGNED_OFF_BY = antigravity (2026-12-31)\nSKILLS_DISCOVERY_ROOT = C:\\Users\\test\\.gemini\\config\\skills\nSKILLS_EXCLUDED = new-user-text, talk-normal\nAGENT_RULES_SYNCED_SHA = 222\nAGENT_RULES_SYNCED_LABEL = skills-set/2026.12.16\nAGENT_RULES_SYNCED_AT = 2026-12-16\n```\n";
	auto hs = parseHarnessMd(sample);
	// ## Shared must NOT produce a bogus harness entry
	assert(hs.length == 2);
	assert(hs[0].name == "cursor" && hs[0].syncedSha == "111");
	assert(hs[0].harnessNames.length == 2 && hs[0].harnessNames[1] == "cursor-cli");
	assert(hs[0].signedOffBy == "cursor (2026-12-31)");
	assert(hs[1].name == "antigravity" && hs[1].skillsExcluded.length == 2);

	auto tmp = buildPath(tempDir(), "arm-harness-stamp-test");
	if (exists(tmp))
		rmdirRecurse(tmp);
	mkdirRecurse(tmp);
	scope (exit)
		if (exists(tmp))
			rmdirRecurse(tmp);
	auto f = buildPath(tmp, "harness.md");
	write(f, sample);
	// Stamp by secondary slug in HARNESS_NAMES
	assert(stampHarnessMd(f, "cursor-cli", "999", "skills-set/2026.12.17", "2026-12-17"));
	auto after = parseHarnessMd(readText(f));
	assert(after[0].syncedSha == "999");
	assert(after[1].syncedSha == "222");

	// Deterministic initial harness.md renders cleanly and parses back without Shared leaking
	auto rendered = renderInitialHarnessMd(tmp, buildPath(tmp, "AgentWorkspace"));
	assert(rendered.canFind("## Shared (all harnesses on this machine)"));
	auto reparsed = parseHarnessMd(rendered);
	assert(reparsed.length >= 1);
	foreach (e; reparsed)
		assert(e.name != "default" || reparsed.length == 1);
}
