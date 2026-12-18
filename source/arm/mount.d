/// Workspace virtual mount (`.agent-rules/`) via junctions/symlinks/copy + gitignore protection.
module arm.mount;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.array : appender, join, replace, split;
import std.file : copy, dirEntries, exists, isDir, isFile, isSymlink, mkdirRecurse, readText, remove, rmdir, rmdirRecurse, SpanMode, write;
import std.json;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, driveName, isAbsolute, pathSplitter, relativePath;
import std.process : environment;
import std.string : indexOf, splitLines, strip, toLower;

import kdl;

import arm.config : RulesConfig;
import arm.model : isoNow, normSlashes, runGit, runQuiet;
import arm.skills : findPersonalRepoPath, resolveLinkTarget;

private immutable string GITIGNORE_BEGIN = "# agent-rules-manager virtual mount (begin)";
private immutable string GITIGNORE_END = "# agent-rules-manager virtual mount (end)";

struct MountEntry
{
	string slot;
	string linkPath;
	string targetPath;
	string mode; // "junction" | "symlink" | "copy" | "skipped-self"
	bool ok;
	string error;
}

struct MountResult
{
	bool ok;
	bool mounted;
	string workspace;
	string mountDir;
	string manifestPath;
	string mode; // "junction" | "symlink" | "copy"
	string gitignoreAction;
	bool ignoredByGit;
	string updatedAt;
	MountEntry[] entries;
	string[] errors;
}

/// Mount layered agent-rules into `<workspace>/.agent-rules/` and protect git status.
MountResult mountWorkspace(
	const RulesConfig cfg,
	string workspaceDir,
	string orgOverride = "",
	bool useCopy = false,
	bool useLocalExclude = false,
)
{
	MountResult res;
	res.updatedAt = isoNow();
	auto ws = workspaceDir.length ? buildNormalizedPath(absolutePath(workspaceDir)) : buildNormalizedPath(absolutePath("."));
	res.workspace = ws;
	res.mountDir = buildPath(ws, ".agent-rules");
	res.manifestPath = buildPath(res.mountDir, "mount.kdl");

	if (!exists(ws) || !isDir(ws))
	{
		res.errors ~= "Workspace directory does not exist: " ~ ws;
		return res;
	}

	// Determine target directories (preferring canonical dev-centr/agent-rules even if legacy config pointed at personal repo)
	auto codeCanonical = cfg.codeRoot.length ? buildNormalizedPath(buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules")) : "";
	auto canonicalDir = (codeCanonical.length && exists(codeCanonical) && isDir(codeCanonical))
		? codeCanonical
		: buildNormalizedPath(cfg.rulesRepoPath);
	auto personalDir = findPersonalRepoPath(cfg.codeRoot, canonicalDir);
	auto skillsDir = buildNormalizedPath(buildPath(canonicalDir, "skills"));
	string orgName = orgOverride.strip;
	if (!orgName.length)
		orgName = detectOwnerFromWorkspace(cfg.codeRoot, ws);
	string orgDir;
	if (orgName.length)
	{
		auto cand = buildNormalizedPath(buildPath(cfg.codeRoot, "github.com", orgName, "agent-rules"));
		if (exists(cand) && isDir(cand) && normSlashes(cand).toLower != normSlashes(canonicalDir).toLower)
			orgDir = cand;
	}

	mkdirRecurse(res.mountDir);

	struct SlotSpec { string slot; string target; }
	SlotSpec[] specs;
	if (exists(canonicalDir) && isDir(canonicalDir))
		specs ~= SlotSpec("canonical", canonicalDir);
	if (personalDir.length && exists(personalDir) && isDir(personalDir))
		specs ~= SlotSpec("personal", personalDir);
	if (orgDir.length)
		specs ~= SlotSpec("org", orgDir);
	if (exists(skillsDir) && isDir(skillsDir))
		specs ~= SlotSpec("skills", skillsDir);

	string overallMode = useCopy ? "copy" : nativeLinkMode();
	foreach (sp; specs)
	{
		MountEntry e;
		e.slot = sp.slot;
		e.linkPath = buildPath(res.mountDir, sp.slot);
		e.targetPath = sp.target;

		// Prevent self-referential mount cycle if mounting inside a rules repo itself
		if (pathEquals(ws, sp.target) || isSubPath(sp.target, ws))
		{
			e.mode = "skipped-self";
			e.ok = true;
			res.entries ~= e;
			continue;
		}

		detachEntry(e.linkPath);

		if (!useCopy)
		{
			string linkErr;
			if (createDirLink(e.linkPath, e.targetPath, linkErr))
			{
				e.mode = nativeLinkMode();
				e.ok = true;
				res.entries ~= e;
				continue;
			}
			// Automatic fallback to copy if junction/symlink fails
			e.error = "Link failed (" ~ linkErr ~ "); falling back to copy.";
		}

		try
		{
			copyTree(e.targetPath, e.linkPath);
			e.mode = "copy";
			e.ok = true;
			overallMode = "copy";
		}
		catch (Exception ex)
		{
			e.mode = "copy";
			e.ok = false;
			e.error = ex.msg;
			res.errors ~= sp.slot ~ ": " ~ ex.msg;
		}
		res.entries ~= e;
	}

	res.mode = overallMode;
	writeWorkspaceBootstrapMd(buildPath(res.mountDir, "BOOTSTRAP.md"), res);
	writeMountManifest(res);
	applyGitIgnoreProtection(ws, useLocalExclude, res.gitignoreAction, res.ignoredByGit, res.errors);

	res.mounted = true;
	res.ok = res.errors.length == 0;
	return res;
}

/// Safely detach `<workspace>/.agent-rules/` without ever touching target repo contents.
MountResult unmountWorkspace(string workspaceDir)
{
	MountResult res;
	res.updatedAt = isoNow();
	auto ws = workspaceDir.length ? buildNormalizedPath(absolutePath(workspaceDir)) : buildNormalizedPath(absolutePath("."));
	res.workspace = ws;
	res.mountDir = buildPath(ws, ".agent-rules");
	res.manifestPath = buildPath(res.mountDir, "mount.kdl");

	if (!exists(res.mountDir))
	{
		res.mounted = false;
		res.ok = true;
		res.gitignoreAction = cleanupGitIgnoreProtection(ws);
		return res;
	}

	if (isDir(res.mountDir))
	{
		try
		{
			foreach (entry; dirEntries(res.mountDir, SpanMode.shallow))
			{
				auto bn = baseName(entry.name);
				MountEntry me;
				me.slot = bn;
				me.linkPath = entry.name;
				if (isReparse(entry.name))
				{
					me.mode = nativeLinkMode();
					me.targetPath = resolveLinkTarget(entry.name);
					detachEntry(entry.name);
					me.ok = !exists(entry.name);
				}
				else if (entry.isDir)
				{
					// Only recurse when it is a plain copied directory, never a junction/symlink
					me.mode = "copy";
					rmdirRecurse(entry.name);
					me.ok = true;
				}
				else
				{
					remove(entry.name);
					me.ok = true;
				}
				res.entries ~= me;
			}
			rmdir(res.mountDir);
		}
		catch (Exception e)
		{
			res.errors ~= e.msg;
		}
	}

	res.gitignoreAction = cleanupGitIgnoreProtection(ws);
	res.mounted = exists(res.mountDir);
	res.ok = !res.mounted && res.errors.length == 0;
	return res;
}

/// Inspect `.agent-rules/` mount state for a workspace.
MountResult inspectMountStatus(string workspaceDir)
{
	MountResult res;
	auto ws = workspaceDir.length ? buildNormalizedPath(absolutePath(workspaceDir)) : buildNormalizedPath(absolutePath("."));
	res.workspace = ws;
	res.mountDir = buildPath(ws, ".agent-rules");
	res.manifestPath = buildPath(res.mountDir, "mount.kdl");
	res.mounted = exists(res.mountDir) && isDir(res.mountDir);

	if (exists(res.manifestPath) && isFile(res.manifestPath))
	{
		try
		{
			auto doc = parseKdl(readText(res.manifestPath));
			if (auto root = doc.node("mount"))
			{
				if (auto p = root.property("mode"))
					res.mode = p.value.asString;
				if (auto p = root.property("gitignore-action"))
					res.gitignoreAction = p.value.asString;
				if (auto p = root.property("updated-at"))
					res.updatedAt = p.value.asString;
				foreach (ch; root.childrenNamed("entry"))
				{
					MountEntry me;
					me.slot = ch.arguments.length ? ch.arguments[0].asString : "";
					if (auto p = ch.property("target")) me.targetPath = p.value.asString;
					if (auto p = ch.property("link")) me.linkPath = p.value.asString;
					if (auto p = ch.property("mode")) me.mode = p.value.asString;
					me.ok = me.linkPath.length && exists(me.linkPath);
					res.entries ~= me;
				}
			}
		}
		catch (Exception)
		{
		}
	}

	auto gitRoot = findGitRoot(ws);
	if (gitRoot.length)
	{
		auto rel = relativePath(res.mountDir, gitRoot);
		auto chk = runGit(gitRoot, ["check-ignore", "-q", normSlashes(rel)]);
		res.ignoredByGit = chk.status == 0;
	}
	res.ok = true;
	return res;
}

private string nativeLinkMode() pure @safe
{
	version (Windows)
		return "junction";
	else
		return "symlink";
}

private bool isReparse(string p)
{
	try
		return isSymlink(p);
	catch (Exception)
		return false;
}

private void detachEntry(string p)
{
	if (!exists(p) && !isReparse(p))
		return;
	if (isReparse(p))
	{
		version (Windows)
		{
			auto rm = runQuiet(["cmd", "/c", "rmdir", p]);
			if (rm.status != 0 && exists(p))
				rmdir(p);
		}
		else
		{
			remove(p);
		}
		return;
	}
	if (isDir(p))
		rmdirRecurse(p);
	else
		remove(p);
}

private bool createDirLink(string linkPath, string targetPath, out string err)
{
	version (Windows)
	{
		auto mk = runQuiet(["cmd", "/c", "mklink", "/J", linkPath, targetPath]);
		if (mk.status != 0)
		{
			err = mk.output.strip;
			return false;
		}
		return true;
	}
	else
	{
		import std.file : symlink;
		try
		{
			symlink(targetPath, linkPath);
			return true;
		}
		catch (Exception e)
		{
			err = e.msg;
			return false;
		}
	}
}

private void copyTree(string srcDir, string dstDir)
{
	mkdirRecurse(dstDir);
	auto normSrc = buildNormalizedPath(srcDir);
	foreach (entry; dirEntries(normSrc, SpanMode.breadth, false))
	{
		auto rel = relativePath(entry.name, normSrc);
		auto normRel = normSlashes(rel);
		if (normRel == ".git" || normRel.startsWith(".git/") || normRel.canFind("/.git/"))
			continue;
		auto outPath = buildPath(dstDir, rel);
		if (entry.isDir)
		{
			mkdirRecurse(outPath);
		}
		else if (entry.isFile)
		{
			mkdirRecurse(dirName(outPath));
			copy(entry.name, outPath);
		}
	}
}

private string detectOwnerFromWorkspace(string codeRoot, string ws)
{
	if (!codeRoot.length)
		return "";
	auto rel = relativePath(ws, buildNormalizedPath(codeRoot));
	if (!rel.length || rel.startsWith("."))
		return "";
	string[] parts;
	foreach (p; pathSplitter(rel))
		parts ~= p;
	if (parts.length >= 2)
		return parts[1];
	return "";
}

private bool pathEquals(string a, string b)
{
	return normSlashes(buildNormalizedPath(a)).toLower == normSlashes(buildNormalizedPath(b)).toLower;
}

private bool isSubPath(string child, string parent)
{
	auto nc = buildNormalizedPath(absolutePath(child));
	auto np = buildNormalizedPath(absolutePath(parent));
	version (Windows)
	{
		if (driveName(nc).toLower != driveName(np).toLower)
			return false;
	}
	auto rel = relativePath(nc, np);
	return rel.length > 0 && rel != "." && !rel.startsWith("..") && !isAbsolute(rel);
}

private void writeMountManifest(const MountResult res)
{
	KdlDocument doc;
	KdlNode root;
	root.name = "mount";
	root.properties ~= KdlProperty("workspace", KdlValue.fromString(res.workspace));
	root.properties ~= KdlProperty("mode", KdlValue.fromString(res.mode));
	root.properties ~= KdlProperty("gitignore-action", KdlValue.fromString(res.gitignoreAction));
	root.properties ~= KdlProperty("updated-at", KdlValue.fromString(res.updatedAt));
	foreach (e; res.entries)
	{
		KdlNode n;
		n.name = "entry";
		n.arguments ~= KdlValue.fromString(e.slot);
		n.properties ~= KdlProperty("link", KdlValue.fromString(e.linkPath));
		n.properties ~= KdlProperty("target", KdlValue.fromString(e.targetPath));
		n.properties ~= KdlProperty("mode", KdlValue.fromString(e.mode));
		root.children ~= n;
	}
	doc.nodes ~= root;
	write(res.manifestPath, writeKdl(doc, KdlVersion.v2, true));
}

private void writeWorkspaceBootstrapMd(string path, const MountResult res)
{
	auto buf = appender!string();
	buf.put("# Workspace Agent Rules Mount (`.agent-rules/`)\n\n");
	buf.put("Mounted `" ~ res.mode ~ "` view for workspace `" ~ res.workspace ~ "` at `" ~ res.updatedAt ~ "`.\n\n");
	buf.put("Read these paths directly inside the workspace (do NOT commit `.agent-rules/`):\n\n");
	foreach (e; res.entries)
		if (e.ok && e.mode != "skipped-self")
			buf.put("- `.agent-rules/" ~ e.slot ~ "/` -> `" ~ e.targetPath ~ "` (`" ~ e.mode ~ "`)\n");
	buf.put("\nPrecedence: Org (`.agent-rules/org/AGENTS.md`) > Personal (`.agent-rules/personal/user.md`) = Portable (`.agent-rules/canonical/user.md`) > Project (`AGENTS.md`).\n");
	write(path, buf.data);
}

private string findGitRoot(string startDir)
{
	auto cur = buildNormalizedPath(startDir);
	while (cur.length)
	{
		if (exists(buildPath(cur, ".git")))
			return cur;
		auto p = dirName(cur);
		if (!p.length || p == cur)
			break;
		cur = p;
	}
	return "";
}

private string resolveGitDir(string gitRoot)
{
	auto dotGit = buildPath(gitRoot, ".git");
	if (isDir(dotGit))
		return dotGit;
	if (isFile(dotGit))
	{
		auto txt = readText(dotGit).strip;
		if (txt.startsWith("gitdir:"))
		{
			auto g = txt[7 .. $].strip;
			return buildNormalizedPath(absolutePath(g, gitRoot));
		}
	}
	return "";
}

private bool isAllowListGitignore(string content)
{
	foreach (raw; content.splitLines())
	{
		auto line = raw.strip;
		if (!line.length || line.startsWith("#"))
			continue;
		return line == "*";
	}
	return false;
}

private void applyGitIgnoreProtection(
	string ws,
	bool useLocalExclude,
	out string action,
	out bool ignoredByGit,
	ref string[] errors,
)
{
	auto gitRoot = findGitRoot(ws);
	if (!gitRoot.length)
	{
		action = "not-a-git-repo";
		ignoredByGit = false;
		return;
	}

	auto mountRel = normSlashes(relativePath(buildPath(ws, ".agent-rules"), gitRoot));
	auto ignorePattern = mountRel ~ "/";
	auto giPath = buildPath(gitRoot, ".gitignore");

	if (!useLocalExclude && exists(giPath) && isFile(giPath))
	{
		auto content = readText(giPath);
		if (isAllowListGitignore(content))
		{
			auto chk = runGit(gitRoot, ["check-ignore", "-q", mountRel]);
			if (chk.status == 0)
			{
				ignoredByGit = true;
				action = "already-ignored-by-allowlist";
				return;
			}
			// If `.git` is incomplete (e.g. test fixture) and allow-list does not re-include mountRel:
			if (!content.canFind("!" ~ mountRel))
			{
				ignoredByGit = true;
				action = "already-ignored-by-allowlist";
				return;
			}
		}
	}

	auto chkExisting = runGit(gitRoot, ["check-ignore", "-q", mountRel]);
	if (chkExisting.status == 0)
	{
		ignoredByGit = true;
		action = "already-ignored";
		return;
	}

	string targetFile;
	if (useLocalExclude)
	{
		auto gd = resolveGitDir(gitRoot);
		if (!gd.length)
		{
			action = "git-dir-not-found";
			return;
		}
		targetFile = buildPath(gd, "info", "exclude");
		action = "added-local-exclude";
	}
	else
	{
		targetFile = giPath;
		action = "added-gitignore";
	}

	try
	{
		mkdirRecurse(dirName(targetFile));
		string cur = exists(targetFile) && isFile(targetFile) ? readText(targetFile) : "";
		if (!cur.canFind(GITIGNORE_BEGIN))
		{
			string sep = cur.canFind("\r\n") ? "\r\n" : "\n";
			if (cur.length && !cur.endsWith("\n"))
				cur ~= sep;
			cur ~= GITIGNORE_BEGIN ~ sep ~ ignorePattern ~ sep ~ GITIGNORE_END ~ sep;
			write(targetFile, cur);
		}
		auto chkAfter = runGit(gitRoot, ["check-ignore", "-q", mountRel]);
		ignoredByGit = chkAfter.status == 0;
	}
	catch (Exception e)
	{
		errors ~= "Failed updating " ~ targetFile ~ ": " ~ e.msg;
	}
}

private string cleanupGitIgnoreProtection(string ws)
{
	auto gitRoot = findGitRoot(ws);
	if (!gitRoot.length)
		return "none";
	string[] candidates = [buildPath(gitRoot, ".gitignore")];
	auto gd = resolveGitDir(gitRoot);
	if (gd.length)
		candidates ~= buildPath(gd, "info", "exclude");
	foreach (f; candidates)
	{
		if (!exists(f) || !isFile(f))
			continue;
		auto txt = readText(f);
		auto b = txt.indexOf(GITIGNORE_BEGIN);
		auto e = txt.indexOf(GITIGNORE_END);
		if (b >= 0 && e > b)
		{
			auto afterEnd = e + GITIGNORE_END.length;
			while (afterEnd < txt.length && (txt[afterEnd] == '\r' || txt[afterEnd] == '\n'))
				afterEnd++;
			auto next = txt[0 .. b] ~ txt[afterEnd .. $];
			write(f, next);
			return "cleaned";
		}
	}
	return "none";
}

JSONValue mountResultToJson(const MountResult r)
{
	JSONValue[] ents;
	foreach (e; r.entries)
	{
		ents ~= JSONValue([
			"slot": JSONValue(e.slot),
			"linkPath": JSONValue(e.linkPath),
			"targetPath": JSONValue(e.targetPath),
			"mode": JSONValue(e.mode),
			"ok": JSONValue(e.ok),
			"error": JSONValue(e.error),
		]);
	}
	JSONValue[] errs;
	foreach (er; r.errors)
		errs ~= JSONValue(er);
	return JSONValue([
		"ok": JSONValue(r.ok),
		"mounted": JSONValue(r.mounted),
		"workspace": JSONValue(r.workspace),
		"mountDir": JSONValue(r.mountDir),
		"manifestPath": JSONValue(r.manifestPath),
		"mode": JSONValue(r.mode),
		"gitignoreAction": JSONValue(r.gitignoreAction),
		"ignoredByGit": JSONValue(r.ignoredByGit),
		"updatedAt": JSONValue(r.updatedAt),
		"entries": JSONValue(ents),
		"errors": JSONValue(errs),
	]);
}

unittest
{
	import std.file : tempDir;

	auto tmp = buildPath(tempDir(), "arm-mount-test");
	if (exists(tmp))
		rmdirRecurse(tmp);
	auto canon = buildPath(tmp, "github.com", "dev-centr", "agent-rules");
	auto ws = buildPath(tmp, "github.com", "dev-centr", "demo-app");
	mkdirRecurse(buildPath(canon, "skills", "demo-skill"));
	mkdirRecurse(buildPath(canon, ".git"));
	mkdirRecurse(ws);
	runQuiet(["git", "-C", ws, "init", "-q"]);
	scope (exit)
	{
		import std.exception : collectException;

		if (exists(ws))
			cast(void) collectException(unmountWorkspace(ws));
		if (exists(tmp))
			cast(void) collectException(rmdirRecurse(tmp));
	}

	auto sentinel = buildPath(canon, "user.md");
	write(sentinel, "# Sentinel rule\n");
	write(buildPath(canon, "skills", "demo-skill", "SKILL.md"), "---\nname: demo-skill\n---\n");
	write(buildPath(ws, ".gitignore"), "*\n!.gitignore\n");

	RulesConfig cfg;
	cfg.codeRoot = tmp;
	cfg.rulesRepoPath = canon;

	auto m = mountWorkspace(cfg, ws);
	assert(m.ok && m.mounted);
	assert(exists(buildPath(ws, ".agent-rules", "BOOTSTRAP.md")));
	assert(exists(buildPath(ws, ".agent-rules", "mount.kdl")));
	assert(exists(buildPath(ws, ".agent-rules", "canonical", "user.md")));
	assert(m.gitignoreAction == "already-ignored-by-allowlist" || m.gitignoreAction == "not-a-git-repo" || m.ignoredByGit);

	auto st = inspectMountStatus(ws);
	assert(st.mounted);

	auto um = unmountWorkspace(ws);
	assert(um.ok && !um.mounted);
	// Critical safety invariant: canonical repo content MUST remain completely intact after unmount
	assert(exists(sentinel));
	assert(readText(sentinel) == "# Sentinel rule\n");
}
