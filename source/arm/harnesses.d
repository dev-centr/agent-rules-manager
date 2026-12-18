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

/// Parse `$CODE_ROOT/harness.md` fenced code blocks (top-level primary + `## Harness: <name>` sections).
HarnessEntry[] parseHarnessMd(string text)
{
	HarnessEntry[] entries;
	HarnessEntry cur;
	bool hasCur = false;
	string pendingSectionName = "";
	bool inFence = false;
	bool isFirstBlock = true;

	void finishCur()
	{
		if (!hasCur)
			return;
		if (!cur.name.length)
			cur.name = pendingSectionName.length ? pendingSectionName : "default";
		cur.configuredInHarnessMd = true;
		entries ~= cur;
		cur = HarnessEntry.init;
		hasCur = false;
	}

	foreach (rawLine; text.splitLines())
	{
		auto line = rawLine.strip;
		if (line.startsWith("## Harness:"))
		{
			finishCur();
			pendingSectionName = line[11 .. $].strip;
			continue;
		}
		if (line.startsWith("```"))
		{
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
		if (!inFence || !line.length || line.startsWith("#"))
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
	string sectionName = "";
	int blockStart = -1;
	int matchStart = -1;
	int matchEnd = -1;

	for (int i = 0; i < cast(int) lines.length; i++)
	{
		auto t = lines[i].strip;
		if (t.startsWith("## Harness:"))
		{
			sectionName = t[11 .. $].strip;
			continue;
		}
		if (t.startsWith("```"))
		{
			if (!inFence)
			{
				inFence = true;
				blockStart = i;
			}
			else
			{
				// Inspect this block for HARNESS_NAME or sectionName match
				string foundName = sectionName;
				foreach (j; blockStart + 1 .. i)
				{
					auto ln = lines[j].strip;
					auto eq = ln.indexOf('=');
					if (eq > 0 && ln[0 .. eq].strip == "HARNESS_NAME")
						foundName = ln[eq + 1 .. $].strip;
				}
				if (foundName.toLower == targetHarness.toLower)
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

JSONValue harnessToJson(const HarnessEntry h)
{
	JSONValue[] excl;
	foreach (s; h.skillsExcluded)
		excl ~= JSONValue(s);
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

	string sample = "# harness.md\n\n```text\nHARNESS_NAME = cursor\nSKILLS_DISCOVERY_ROOT = C:\\Users\\test\\.cursor\\skills\nAGENT_RULES_SYNCED_SHA = 111\nAGENT_RULES_SYNCED_LABEL = skills-set/2026.12.09\nAGENT_RULES_SYNCED_AT = 2026-12-12\n```\n\n## Harness: antigravity\n\n```text\nHARNESS_NAME = antigravity\nSKILLS_DISCOVERY_ROOT = C:\\Users\\test\\.gemini\\config\\skills\nSKILLS_EXCLUDED = new-user-text, talk-normal\nAGENT_RULES_SYNCED_SHA = 222\nAGENT_RULES_SYNCED_LABEL = skills-set/2026.12.16\nAGENT_RULES_SYNCED_AT = 2026-12-16\n```\n";
	auto hs = parseHarnessMd(sample);
	assert(hs.length == 2);
	assert(hs[0].name == "cursor" && hs[0].syncedSha == "111");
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
	assert(stampHarnessMd(f, "cursor", "999", "skills-set/2026.12.17", "2026-12-17"));
	auto after = parseHarnessMd(readText(f));
	assert(after[0].syncedSha == "999");
	assert(after[1].syncedSha == "222");
}
