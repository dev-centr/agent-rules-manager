/// Skill catalog parsing, cross-harness discovery audit, and deterministic quota-free sync.
module arm.skills;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : split;
import std.datetime.systime : Clock;
import std.file : dirEntries, exists, isDir, isFile, isSymlink, mkdirRecurse, readText, remove, rmdir, SpanMode;
import std.json;
import std.path : baseName, buildNormalizedPath, buildPath;
import std.process : environment;
import std.string : indexOf, splitLines, strip, toLower;

import arm.harnesses : HarnessEntry, stampHarnessMd;
import arm.model : normSlashes, runGit, runQuiet;

struct SkillSpec
{
	string name;
	string source = "canonical"; // "canonical" | "personal"
	string catalogStatus = "active"; // "active" | "deprecated" | "unlisted"
	string triggers;
	string notes;
	string description;
	string sourceDir;
	string skillMdPath;
	bool hasSkillMd;
}

struct HarnessSkillAudit
{
	string harness;
	string skill;
	string state; // "linked" | "copied" | "missing" | "broken" | "wrong-target" | "excluded" | "deprecated" | "personal-local" | "no-root"
	string installedPath;
	string actualTarget;
	string expectedTarget;
}

struct SyncActionResult
{
	string harness;
	bool ok;
	bool dryRun;
	string[] linked;
	string[] repaired;
	string[] skippedExcluded;
	string[] preservedLocal;
	string[] errors;
	string stampedSha;
	string stampedLabel;
	string stampedAt;
}

/// Resolve personal agent-rules repo path if present and distinct from canonical.
string findPersonalRepoPath(string codeRoot, string canonicalRepoPath)
{
	auto user = environment.get("GITHUB_USER", "AMDphreak");
	if (!user.length || !codeRoot.length)
		return "";
	auto cand = buildNormalizedPath(buildPath(codeRoot, "github.com", user, "agent-rules"));
	if (exists(cand) && isDir(cand) && normSlashes(cand).toLower != normSlashes(buildNormalizedPath(canonicalRepoPath)).toLower)
		return cand;
	return "";
}

/// Load skills from canonical `skills/` + `CATALOG.md` and optional personal fork `skills/` + `CATALOG.md`.
SkillSpec[] loadSkillCatalog(string codeRoot, string canonicalRepoPath)
{
	SkillSpec[string] byName;

	void ingestTree(string repoPath, string sourceLabel)
	{
		if (!repoPath.length || !exists(repoPath))
			return;
		auto skillsRoot = buildPath(repoPath, "skills");
		if (!exists(skillsRoot) || !isDir(skillsRoot))
			return;

		auto catPath = buildPath(skillsRoot, "CATALOG.md");
		if (exists(catPath) && isFile(catPath))
		{
			foreach (row; parseCatalogMd(readText(catPath)))
			{
				SkillSpec s;
				s.name = row.name;
				s.source = sourceLabel;
				s.catalogStatus = row.status.length ? row.status : "active";
				s.triggers = row.triggers;
				s.notes = row.notes;
				s.sourceDir = buildNormalizedPath(buildPath(skillsRoot, row.name));
				s.skillMdPath = buildPath(s.sourceDir, "SKILL.md");
				s.hasSkillMd = exists(s.skillMdPath) && isFile(s.skillMdPath);
				if (s.hasSkillMd)
					s.description = parseSkillDescription(readText(s.skillMdPath));
				byName[row.name] = s;
			}
		}

		// Also pick up on-disk skill folders containing SKILL.md not listed in CATALOG.md
		try
		{
			foreach (entry; dirEntries(skillsRoot, SpanMode.shallow))
			{
				if (!entry.isDir)
					continue;
				auto name = baseName(entry.name);
				if (name.startsWith("."))
					continue;
				auto smd = buildPath(entry.name, "SKILL.md");
				if (!exists(smd) || !isFile(smd))
					continue;
				if (name !in byName)
				{
					SkillSpec s;
					s.name = name;
					s.source = sourceLabel;
					s.catalogStatus = "unlisted";
					s.sourceDir = buildNormalizedPath(entry.name);
					s.skillMdPath = smd;
					s.hasSkillMd = true;
					s.description = parseSkillDescription(readText(smd));
					byName[name] = s;
				}
			}
		}
		catch (Exception)
		{
		}
	}

	ingestTree(canonicalRepoPath, "canonical");
	auto personal = findPersonalRepoPath(codeRoot, canonicalRepoPath);
	if (personal.length)
		ingestTree(personal, "personal");

	SkillSpec[] result;
	foreach (s; byName)
		result ~= s;
	result.sort!((a, b) => a.name.toLower < b.name.toLower);
	return result;
}

private struct CatalogRow
{
	string name;
	string triggers;
	string status;
	string notes;
}

private CatalogRow[] parseCatalogMd(string text)
{
	CatalogRow[] rows;
	foreach (rawLine; text.splitLines())
	{
		auto line = rawLine.strip;
		if (!line.startsWith("|"))
			continue;
		auto parts = line.split("|");
		if (parts.length < 5)
			continue;
		auto col1 = parts[1].strip;
		if (!col1.startsWith("`") || col1.length < 3)
			continue;
		auto endTick = col1[1 .. $].indexOf('`');
		if (endTick <= 0)
			continue;
		auto name = col1[1 .. 1 + endTick].strip;
		if (!name.length || name == "Skill")
			continue;
		CatalogRow r;
		r.name = name;
		r.triggers = parts[2].strip;
		r.status = parts[3].strip.toLower;
		r.notes = parts[4].strip;
		rows ~= r;
	}
	return rows;
}

private string parseSkillDescription(string text)
{
	auto lines = text.splitLines();
	if (!lines.length || lines[0].strip != "---")
		return "";
	bool collecting = false;
	string desc;
	for (size_t i = 1; i < lines.length; i++)
	{
		auto raw = lines[i];
		auto s = raw.strip;
		if (s == "---")
			break;
		if (s.startsWith("description:"))
		{
			auto rest = s[12 .. $].strip;
			if (rest != ">-" && rest != "|" && rest != ">")
			{
				if (rest.length >= 2 && ((rest[0] == '"' && rest[$ - 1] == '"') || (rest[0] == '\'' && rest[$ - 1] == '\'')))
					rest = rest[1 .. $ - 1];
				return rest;
			}
			collecting = true;
			continue;
		}
		if (collecting)
		{
			if (!raw.startsWith(" ") && !raw.startsWith("\t") && s.canFind(":"))
				break;
			if (s.length)
				desc = desc.length ? (desc ~ " " ~ s) : s;
		}
	}
	return desc;
}

/// Resolve the real target of a directory junction or symlink, or "" if not a link/unresolvable.
string resolveLinkTarget(string linkPath)
{
	if (!exists(linkPath))
		return "";
	version (Windows)
	{
		import core.sys.windows.windows;
		import std.utf : toUTF16z, toUTF8;

		enum FILE_FLAG_BACKUP_SEMANTICS_ = 0x02000000;
		enum FILE_SHARE_ALL = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
		auto h = CreateFileW(linkPath.toUTF16z, 0, FILE_SHARE_ALL, null, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS_, null);
		if (h == INVALID_HANDLE_VALUE)
			return "";
		scope (exit)
			CloseHandle(h);
		wchar[1024] buf;
		auto n = GetFinalPathNameByHandleW(h, buf.ptr, cast(DWORD) buf.length, 0);
		if (n == 0 || n >= buf.length)
			return "";
		auto resolved = toUTF8(buf[0 .. n]);
		if (resolved.startsWith(`\\?\UNC\`))
			resolved = `\\` ~ resolved[8 .. $];
		else if (resolved.startsWith(`\\?\`))
			resolved = resolved[4 .. $];
		return buildNormalizedPath(resolved);
	}
	else
	{
		import std.file : readLink;

		try
			return buildNormalizedPath(readLink(linkPath));
		catch (Exception)
			return "";
	}
}

private bool isReparseLink(string path)
{
	try
		return isSymlink(path);
	catch (Exception)
		return false;
}

private bool isExcluded(const HarnessEntry h, string skillName)
{
	auto low = skillName.toLower;
	foreach (e; h.skillsExcluded)
		if (e.toLower == low)
			return true;
	return false;
}

/// Audit all catalog skills against every harness + detect personal-local entries in each discovery root.
HarnessSkillAudit[] auditSkillMatrix(const SkillSpec[] catalog, const HarnessEntry[] harnesses)
{
	HarnessSkillAudit[] rows;
	bool[string] inCatalog;
	foreach (s; catalog)
		inCatalog[s.name.toLower] = true;

	foreach (h; harnesses)
	{
		foreach (s; catalog)
		{
			HarnessSkillAudit a;
			a.harness = h.name;
			a.skill = s.name;
			a.expectedTarget = s.sourceDir;

			if (!h.skillsDiscoveryRoot.length)
			{
				a.state = "no-root";
				rows ~= a;
				continue;
			}

			a.installedPath = buildPath(h.skillsDiscoveryRoot, s.name);
			if (isExcluded(h, s.name))
			{
				a.state = "excluded";
				rows ~= a;
				continue;
			}
			if (s.catalogStatus == "deprecated")
			{
				a.state = exists(a.installedPath) ? "deprecated" : "excluded";
				rows ~= a;
				continue;
			}
			if (!exists(a.installedPath))
			{
				a.state = isReparseLink(a.installedPath) ? "broken" : "missing";
				rows ~= a;
				continue;
			}
			if (isReparseLink(a.installedPath))
			{
				auto tgt = resolveLinkTarget(a.installedPath);
				a.actualTarget = tgt;
				if (!tgt.length || !exists(buildPath(a.installedPath, "SKILL.md")))
					a.state = "broken";
				else if (normSlashes(tgt).toLower == normSlashes(buildNormalizedPath(s.sourceDir)).toLower)
					a.state = "linked";
				else
					a.state = "wrong-target";
			}
			else
			{
				a.state = exists(buildPath(a.installedPath, "SKILL.md")) ? "copied" : "broken";
			}
			rows ~= a;
		}

		// Detect personal-local entries under discovery root not in catalog
		if (h.skillsDiscoveryRootExists)
		{
			try
			{
				foreach (entry; dirEntries(h.skillsDiscoveryRoot, SpanMode.shallow))
				{
					auto bn = baseName(entry.name);
					if (bn.startsWith("."))
						continue;
					if (bn.toLower in inCatalog)
						continue;
					HarnessSkillAudit a;
					a.harness = h.name;
					a.skill = bn;
					a.installedPath = entry.name;
					a.state = "personal-local";
					if (isReparseLink(entry.name))
						a.actualTarget = resolveLinkTarget(entry.name);
					rows ~= a;
				}
			}
			catch (Exception)
			{
			}
		}
	}
	return rows;
}

/// Create or replace a single skill junction/symlink.
bool linkSkill(string linkPath, string targetDir, out string err)
{
	if (!exists(targetDir) || !isDir(targetDir))
	{
		err = "target skill directory does not exist: " ~ targetDir;
		return false;
	}
	try
	{
		if (exists(linkPath) || isReparseLink(linkPath))
		{
			if (isReparseLink(linkPath))
			{
				version (Windows)
				{
					auto rm = runQuiet(["cmd", "/c", "rmdir", linkPath]);
					if (rm.status != 0 && exists(linkPath))
						rmdir(linkPath);
				}
				else
				{
					remove(linkPath);
				}
			}
			else
			{
				err = "refusing to overwrite non-junction directory without --force: " ~ linkPath;
				return false;
			}
		}
		version (Windows)
		{
			auto mk = runQuiet(["cmd", "/c", "mklink", "/J", linkPath, targetDir]);
			if (mk.status != 0)
			{
				err = "mklink /J failed: " ~ mk.output.strip;
				return false;
			}
		}
		else
		{
			import std.file : symlink;

			symlink(targetDir, linkPath);
		}
		return true;
	}
	catch (Exception e)
	{
		err = e.msg;
		return false;
	}
}

/// Deterministically reconcile skill links for a single harness and stamp `$CODE_ROOT/harness.md`.
SyncActionResult syncHarness(
	const HarnessEntry h,
	const SkillSpec[] catalog,
	string harnessMdPath,
	string canonicalRepoPath,
	bool dryRun = false,
	bool force = false,
)
{
	SyncActionResult res;
	res.harness = h.name;
	res.dryRun = dryRun;

	if (!h.skillsDiscoveryRoot.length)
	{
		res.ok = false;
		res.errors ~= "Harness '" ~ h.name ~ "' has no SKILLS_DISCOVERY_ROOT configured.";
		return res;
	}

	if (!dryRun && !exists(h.skillsDiscoveryRoot))
	{
		try
			mkdirRecurse(h.skillsDiscoveryRoot);
		catch (Exception e)
		{
			res.ok = false;
			res.errors ~= "Cannot create skills discovery root: " ~ e.msg;
			return res;
		}
	}

	auto audit = auditSkillMatrix(catalog, [h]);
	foreach (row; audit)
	{
		if (row.state == "excluded")
		{
			res.skippedExcluded ~= row.skill;
			continue;
		}
		if (row.state == "personal-local")
		{
			res.preservedLocal ~= row.skill;
			continue;
		}
		if (row.state == "linked" || row.state == "no-root")
			continue;

		if (row.state == "missing")
		{
			if (dryRun)
			{
				res.linked ~= row.skill;
			}
			else
			{
				string err;
				if (linkSkill(row.installedPath, row.expectedTarget, err))
					res.linked ~= row.skill;
				else
					res.errors ~= row.skill ~ ": " ~ err;
			}
			continue;
		}

		if (row.state == "broken" || row.state == "wrong-target" || (row.state == "copied" && force))
		{
			if (dryRun)
			{
				res.repaired ~= row.skill;
			}
			else
			{
				if (row.state == "copied" && force)
				{
					import std.file : rmdirRecurse;

					try
						rmdirRecurse(row.installedPath);
					catch (Exception e)
					{
						res.errors ~= row.skill ~ ": " ~ e.msg;
						continue;
					}
				}
				string err;
				if (linkSkill(row.installedPath, row.expectedTarget, err))
					res.repaired ~= row.skill;
				else
					res.errors ~= row.skill ~ ": " ~ err;
			}
		}
	}

	// Stamp harness.md with canonical HEAD, nearest skills-set/* tag, and ISO date
	auto rHead = runGit(canonicalRepoPath, ["rev-parse", "HEAD"]);
	auto rLabel = runGit(canonicalRepoPath, ["describe", "--tags", "--abbrev=0", "--match", "skills-set/*", "HEAD"]);
	res.stampedSha = rHead.status == 0 ? rHead.output.strip : "";
	res.stampedLabel = rLabel.status == 0 ? rLabel.output.strip : "";
	auto dt = Clock.currTime;
	import std.format : format;
	res.stampedAt = format("%04d-%02d-%02d", dt.year, cast(int) dt.month, dt.day);

	if (!dryRun && h.configuredInHarnessMd && res.errors.length == 0 && res.stampedSha.length)
	{
		if (!stampHarnessMd(harnessMdPath, h.name, res.stampedSha, res.stampedLabel, res.stampedAt))
			res.errors ~= "Failed to update harness.md stamp for " ~ h.name;
	}

	res.ok = res.errors.length == 0;
	return res;
}

JSONValue skillCatalogToJson(const SkillSpec[] list)
{
	JSONValue[] arr;
	foreach (s; list)
	{
		arr ~= JSONValue([
			"name": JSONValue(s.name),
			"source": JSONValue(s.source),
			"catalogStatus": JSONValue(s.catalogStatus),
			"triggers": JSONValue(s.triggers),
			"notes": JSONValue(s.notes),
			"description": JSONValue(s.description),
			"sourceDir": JSONValue(s.sourceDir),
			"skillMdPath": JSONValue(s.skillMdPath),
			"hasSkillMd": JSONValue(s.hasSkillMd),
		]);
	}
	return JSONValue(arr);
}

JSONValue auditMatrixToJson(const HarnessSkillAudit[] rows)
{
	JSONValue[] arr;
	foreach (r; rows)
	{
		arr ~= JSONValue([
			"harness": JSONValue(r.harness),
			"skill": JSONValue(r.skill),
			"state": JSONValue(r.state),
			"installedPath": JSONValue(r.installedPath),
			"actualTarget": JSONValue(r.actualTarget),
			"expectedTarget": JSONValue(r.expectedTarget),
		]);
	}
	return JSONValue(arr);
}

JSONValue syncResultToJson(const SyncActionResult r)
{
	JSONValue[] toArr(const string[] xs)
	{
		JSONValue[] a;
		foreach (x; xs)
			a ~= JSONValue(x);
		return a;
	}
	return JSONValue([
		"harness": JSONValue(r.harness),
		"ok": JSONValue(r.ok),
		"dryRun": JSONValue(r.dryRun),
		"linked": JSONValue(toArr(r.linked)),
		"repaired": JSONValue(toArr(r.repaired)),
		"skippedExcluded": JSONValue(toArr(r.skippedExcluded)),
		"preservedLocal": JSONValue(toArr(r.preservedLocal)),
		"errors": JSONValue(toArr(r.errors)),
		"stampedSha": JSONValue(r.stampedSha),
		"stampedLabel": JSONValue(r.stampedLabel),
		"stampedAt": JSONValue(r.stampedAt),
	]);
}

unittest
{
	auto cat = "# Skills\n\n| Skill | Triggers on | Status | Notes |\n| --- | --- | --- | --- |\n| `sync-agent-rules` | drift, sync | active | details |\n| `old-skill` | old | deprecated | skip |\n";
	auto rows = parseCatalogMd(cat);
	assert(rows.length == 2);
	assert(rows[0].name == "sync-agent-rules" && rows[0].status == "active");
	assert(rows[1].status == "deprecated");

	auto desc = parseSkillDescription("---\nname: demo\ndescription: >-\n  First line,\n  second line.\n---\n# Body\n");
	assert(desc == "First line, second line.");
}
