/// Discover and inspect local & remote agent-rules repositories and persist state.kdl.
module arm.repos;

import std.algorithm.searching : canFind, startsWith;
import std.algorithm.sorting : sort;
import std.array : replace, split;
import std.conv : to;
import std.datetime.systime : Clock;
import std.file : dirEntries, exists, getSize, isDir, mkdirRecurse, readText, rmdirRecurse, SpanMode, timeLastModified, write;
import std.json;
import std.path : baseName, buildNormalizedPath, buildPath, dirName;
import std.process : environment, thisProcessID;
import std.stdio : stderr;
import std.string : splitLines, strip, toLower;

import arm.client.protocol : stateDir;
import arm.config : RulesConfig;
import arm.guard : GuardReport, guardReportToJson, inspectIncoming;
import arm.model : isoNow, normSlashes, runGit;

struct RepoStatus
{
	string name;
	string role = "org-wrapper"; // "canonical" | "org-wrapper" | "personal" | "product" | "custom"
	string path;
	string remoteUrl;
	string branch;
	string head;
	string headFull;
	string nearestTag;
	string remoteHead;
	string remoteHeadFull;
	string remoteTag;
	int ahead;
	int behind;
	bool dirty;
	string[] dirtyFiles;
	bool locked;
	string state = "unknown"; // "in-sync" | "ahead" | "behind" | "diverged" | "dirty" | "pushing" | "error"
	string lastFetchAt;
	string lastPushAt;
	string lastError;
}

string stateFilePath()
{
	return buildPath(stateDir(), "state.kdl");
}

struct DiscoveredRepo
{
	string path;
	string role;
}

DiscoveredRepo[] discoverRulesRepos(const RulesConfig cfg)
{
	DiscoveredRepo[] repos;
	bool[string] seen;

	void addIfRepo(string p, string role)
	{
		if (!p.length)
			return;
		auto norm = buildNormalizedPath(p);
		if (!exists(buildPath(norm, ".git")))
			return;
		auto key = normSlashes(norm).toLower;
		if (key in seen)
			return;
		seen[key] = true;
		repos ~= DiscoveredRepo(norm, role);
	}

	auto ghUser = environment.get("GITHUB_USER", "AMDphreak").toLower;

	if (cfg.codeRoot.length)
	{
		auto canonical = buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules");
		addIfRepo(canonical, "canonical");

		auto product = buildPath(cfg.codeRoot, "github.com", "dev-centr", "devcentr-agent-rules");
		addIfRepo(product, "product");

		auto ghRoot = buildPath(cfg.codeRoot, "github.com");
		if (exists(ghRoot) && isDir(ghRoot))
		{
			try
			{
				foreach (entry; dirEntries(ghRoot, SpanMode.shallow))
				{
					if (!entry.isDir)
						continue;
					auto owner = baseName(entry.name);
					if (owner.startsWith("."))
						continue;
					auto candidate = buildPath(entry.name, "agent-rules");
					if (!exists(buildPath(candidate, ".git")))
						continue;
					auto role = owner.toLower == ghUser ? "personal" : (owner.toLower == "dev-centr" ? "canonical" : "org-wrapper");
					addIfRepo(candidate, role);
				}
			}
			catch (Exception)
			{
			}
		}
	}

	if (cfg.rulesRepoPath.length)
		addIfRepo(cfg.rulesRepoPath, "canonical");

	foreach (p; cfg.syncRepos)
		addIfRepo(p, "custom");

	repos.sort!((a, b) => a.path.toLower < b.path.toLower);
	return repos;
}

private string fileMeta(string path)
{
	if (!path.length || !exists(path))
		return "-";
	try
		return timeLastModified(path).stdTime.to!string ~ ":" ~ getSize(path).to!string;
	catch (Exception)
		return "?";
}

/// Resolve `.git` for a normal checkout or a worktree pointer file.
string gitDirOf(string repoPath)
{
	auto dot = buildPath(repoPath, ".git");
	if (!exists(dot))
		return "";
	try
	{
		if (isDir(dot))
			return dot;
		auto text = readText(dot).strip;
		if (text.length < 7 || text[0 .. 7].toLower != "gitdir:")
			return "";
		auto target = text[7 .. $].strip;
		if (!target.length)
			return "";
		if ((target.length >= 2 && target[1] == ':') || target.startsWith("/") || target.startsWith("\\"))
			return buildNormalizedPath(target);
		return buildNormalizedPath(buildPath(repoPath, target));
	}
	catch (Exception)
		return "";
}

private string commonGitDir(string gitDir)
{
	auto marker = buildPath(gitDir, "commondir");
	if (!exists(marker))
		return gitDir;
	try
	{
		auto target = readText(marker).strip;
		if (!target.length)
			return gitDir;
		if ((target.length >= 2 && target[1] == ':') || target.startsWith("/") || target.startsWith("\\"))
			return buildNormalizedPath(target);
		return buildNormalizedPath(buildPath(gitDir, target));
	}
	catch (Exception)
		return gitDir;
}

/// Cheap local fingerprint of git metadata. Empty when `repoPath` is not a checkout.
/// The background engine compares this instead of spawning git on every tick.
string repoGitStamp(string repoPath)
{
	auto gitDir = gitDirOf(repoPath);
	if (!gitDir.length)
		return "";
	auto common = commonGitDir(gitDir);
	string head;
	try
	{
		auto headPath = buildPath(gitDir, "HEAD");
		if (exists(headPath))
			head = readText(headPath).strip;
	}
	catch (Exception)
		head = "";
	string branchMeta = "-";
	if (head.startsWith("ref:"))
	{
		auto refName = head[4 .. $].strip;
		if (refName.length)
			branchMeta = fileMeta(buildPath(common, refName));
	}
	return head
		~ "|" ~ fileMeta(buildPath(gitDir, "index"))
		~ "|" ~ fileMeta(buildPath(gitDir, "FETCH_HEAD"))
		~ "|" ~ fileMeta(buildPath(common, "packed-refs"))
		~ "|" ~ branchMeta
		~ "|" ~ fileMeta(buildPath(gitDir, "ORIG_HEAD"))
		~ "|" ~ (exists(buildPath(gitDir, "index.lock")) ? "locked" : "open");
}

private void removeTempRepo(string tmp)
{
	try
	{
		if (!exists(tmp))
			return;
		version (Windows)
		{
			// Git marks object files read-only. Phobos rmdirRecurse cannot
			// delete those on Windows, so a leftover stamp repo poisons the next run.
			import std.file : getAttributes, setAttributes;
			foreach (entry; dirEntries(tmp, SpanMode.depth))
			{
				try
				{
					auto attrs = getAttributes(entry.name);
					if (attrs & 1)
						setAttributes(entry.name, attrs & ~1u);
				}
				catch (Exception)
				{
				}
			}
		}
		rmdirRecurse(tmp);
	}
	catch (Exception)
	{
	}
}

unittest
{
	import std.file : mkdirRecurse, tempDir, write;
	import std.path : buildPath;
	import arm.model : runGit;

	auto tmp = buildPath(tempDir(), "arm-git-stamp-" ~ thisProcessID.to!string);
	removeTempRepo(tmp);
	mkdirRecurse(tmp);
	scope (exit)
		removeTempRepo(tmp);
	assert(runGit(tmp, ["init", "-q"]).status == 0);
	assert(runGit(tmp, ["config", "user.email", "stamp@example.test"]).status == 0);
	assert(runGit(tmp, ["config", "user.name", "Stamp Test"]).status == 0);
	write(buildPath(tmp, "note.txt"), "one\n");
	assert(runGit(tmp, ["add", "note.txt"]).status == 0);
	assert(runGit(tmp, ["commit", "-q", "-m", "seed"]).status == 0);
	auto before = repoGitStamp(tmp);
	assert(before.length > 0);
	write(buildPath(tmp, "note.txt"), "two\n");
	assert(repoGitStamp(tmp) == before, "a working-tree edit must not change the git metadata stamp");
	assert(runGit(tmp, ["add", "note.txt"]).status == 0);
	assert(repoGitStamp(tmp) != before, "staging a file must change the git metadata stamp");
}

RepoStatus inspectRepo(string repoPath, string role, bool autoPush = false, string prevFetchAt = "", string prevPushAt = "")
{
	RepoStatus st;
	st.path = repoPath;
	st.role = role;
	auto owner = baseName(dirName(repoPath));
	st.name = owner.length ? (owner ~ "/" ~ baseName(repoPath)) : baseName(repoPath);
	st.lastFetchAt = prevFetchAt;
	st.lastPushAt = prevPushAt;

	auto rBranch = runGit(repoPath, ["rev-parse", "--abbrev-ref", "HEAD"]);
	if (rBranch.status == 0)
		st.branch = rBranch.output.strip;

	auto rHead = runGit(repoPath, ["rev-parse", "--short", "HEAD"]);
	if (rHead.status == 0)
		st.head = rHead.output.strip;

	auto rHeadFull = runGit(repoPath, ["rev-parse", "HEAD"]);
	if (rHeadFull.status == 0)
		st.headFull = rHeadFull.output.strip;

	auto rTag = runGit(repoPath, ["describe", "--tags", "--abbrev=0", "--match", "skills-set/*", "HEAD"]);
	if (rTag.status == 0)
		st.nearestTag = rTag.output.strip;

	auto rRem = runGit(repoPath, ["remote", "get-url", "origin"]);
	if (rRem.status == 0)
		st.remoteUrl = rRem.output.strip;

	auto rUpShort = runGit(repoPath, ["rev-parse", "--short", "@{u}"]);
	if (rUpShort.status == 0)
		st.remoteHead = rUpShort.output.strip;

	auto rUpFull = runGit(repoPath, ["rev-parse", "@{u}"]);
	if (rUpFull.status == 0)
		st.remoteHeadFull = rUpFull.output.strip;

	auto rUpTag = runGit(repoPath, ["describe", "--tags", "--abbrev=0", "--match", "skills-set/*", "@{u}"]);
	if (rUpTag.status == 0)
		st.remoteTag = rUpTag.output.strip;

	auto rPorc = runGit(repoPath, ["status", "--porcelain"]);
	if (rPorc.status == 0)
	{
		foreach (ln; rPorc.output.splitLines())
		{
			if (ln.strip.length)
				st.dirtyFiles ~= ln.strip;
		}
		st.dirty = st.dirtyFiles.length > 0;
	}

	auto rAb = runGit(repoPath, ["rev-list", "--left-right", "--count", "@{u}...HEAD"]);
	if (rAb.status == 0 && rAb.output.strip.length)
	{
		auto parts = rAb.output.strip.split();
		if (parts.length >= 2)
		{
			try
			{
				st.behind = parts[0].to!int;
				st.ahead = parts[1].to!int;
			}
			catch (Exception)
			{
			}
		}
	}

	st.locked = exists(buildPath(repoPath, ".git", "index.lock"));
	if (autoPush && st.ahead > 0 && st.behind == 0 && !st.dirty && !st.locked)
	{
		st.state = "pushing";
		auto rPush = runGit(repoPath, ["push"]);
		if (rPush.status == 0)
		{
			st.ahead = 0;
			st.remoteHead = st.head;
			st.remoteHeadFull = st.headFull;
			st.lastPushAt = isoNow();
			st.lastError = "";
		}
		else
		{
			st.lastError = rPush.output.strip;
			st.state = "error";
			return st;
		}
	}

	if (st.dirty)
		st.state = "dirty";
	else if (st.ahead > 0 && st.behind > 0)
		st.state = "diverged";
	else if (st.ahead > 0)
		st.state = "ahead";
	else if (st.behind > 0)
		st.state = "behind";
	else
		st.state = "in-sync";
	return st;
}

RepoStatus fetchAndInspectRepo(string repoPath, string role, string prevPushAt = "")
{
	auto rFetch = runGit(repoPath, ["fetch", "--tags", "--prune", "origin"]);
	auto st = inspectRepo(repoPath, role, false, isoNow(), prevPushAt);
	if (rFetch.status != 0)
	{
		st.lastError = rFetch.output.strip;
		if (!st.lastError.length)
			st.lastError = "git fetch failed";
	}
	return st;
}

struct PullResult
{
	bool ok;
	bool blocked;
	string message;
	RepoStatus repo;
	GuardReport guard;
}

/// Guarded pull: runs rules-supply-chain-guard on HEAD..@{u} first.
PullResult guardedPullRepo(string repoPath, string role, bool allowOverride = false)
{
	PullResult pr;
	auto fetchRes = runGit(repoPath, ["fetch", "--tags", "--prune", "origin"]);
	if (fetchRes.status != 0)
	{
		pr.ok = false;
		pr.message = "git fetch failed: " ~ fetchRes.output.strip;
		pr.repo = inspectRepo(repoPath, role, false);
		return pr;
	}

	pr.guard = inspectIncoming(repoPath, role, "HEAD", "@{u}");
	if (pr.guard.status == "error")
	{
		pr.ok = false;
		pr.message = "supply-chain guard error: " ~ pr.guard.error;
		pr.repo = inspectRepo(repoPath, role, false, isoNow());
		return pr;
	}
	if (pr.guard.status == "blocked" && !allowOverride)
	{
		pr.ok = false;
		pr.blocked = true;
		pr.message = "Blocked by rules-supply-chain-guard: suspicious incoming diff or tampered guard files. Local repo kept pinned at HEAD.";
		pr.repo = inspectRepo(repoPath, role, false, isoNow());
		return pr;
	}
	if (pr.guard.status == "clean" || pr.guard.incomingCount == 0)
	{
		pr.ok = true;
		pr.message = "Already up to date.";
		pr.repo = inspectRepo(repoPath, role, false, isoNow());
		return pr;
	}

	auto pullRes = runGit(repoPath, ["merge", "--ff-only", "@{u}"]);
	if (pullRes.status != 0)
	{
		pr.ok = false;
		pr.message = "Fast-forward pull failed (resolve local divergence manually): " ~ pullRes.output.strip;
		pr.repo = inspectRepo(repoPath, role, false, isoNow());
		return pr;
	}
	pr.ok = true;
	pr.message = "Pulled " ~ pr.guard.incomingCount.to!string ~ " commit(s) after passing supply-chain guard.";
	pr.repo = inspectRepo(repoPath, role, false, isoNow());
	return pr;
}

RepoStatus pushRepo(string repoPath, string role)
{
	auto st = inspectRepo(repoPath, role, false);
	if (st.dirty)
	{
		st.lastError = "Working tree has uncommitted changes; commit before pushing.";
		return st;
	}
	if (st.locked)
	{
		st.lastError = "Git index.lock exists; wait for active git operation to finish.";
		return st;
	}
	auto rPush = runGit(repoPath, ["push"]);
	if (rPush.status != 0)
	{
		st = inspectRepo(repoPath, role, false);
		st.lastError = rPush.output.strip;
		st.state = "error";
		return st;
	}
	return inspectRepo(repoPath, role, false, "", isoNow());
}

private string kdlEsc(string s)
{
	return s.replace("\\", "\\\\").replace("\"", "\\\"");
}

/// Write backward-compatible `%LOCALAPPDATA%\DevCentr\RulesManager\state.kdl`.
void writeStateFile(const RulesConfig cfg, const RepoStatus[] statuses)
{
	import core.atomic : atomicOp;
	import std.file : remove, rename;

	static shared ulong tmpSeq;

	try
	{
		auto p = stateFilePath();
		mkdirRecurse(dirName(p));
		string buf = "// Written by agent-rules (dev-centr/agent-rules-manager). Agents read this to detect rules-manager presence.\n";
		buf ~= "rules-manager pid=" ~ thisProcessID.to!string
			~ " ipc-port=" ~ cfg.ipcPort.to!string
			~ " auto-push=" ~ (cfg.autoPush ? "true" : "false")
			~ " updated-at=\"" ~ isoNow() ~ "\" {\n";
		foreach (st; statuses)
		{
			buf ~= "    repo \"" ~ kdlEsc(st.name) ~ "\""
				~ " path=\"" ~ kdlEsc(st.path) ~ "\""
				~ " branch=\"" ~ kdlEsc(st.branch) ~ "\""
				~ " head=\"" ~ kdlEsc(st.head) ~ "\""
				~ " ahead=" ~ st.ahead.to!string
				~ " behind=" ~ st.behind.to!string
				~ " dirty=" ~ (st.dirty ? "true" : "false")
				~ " state=\"" ~ kdlEsc(st.state) ~ "\"";
			if (st.lastPushAt.length)
				buf ~= " last-push-at=\"" ~ kdlEsc(st.lastPushAt) ~ "\"";
			if (st.lastError.length)
				buf ~= " last-error=\"" ~ kdlEsc(st.lastError) ~ "\"";
			buf ~= "\n";
		}
		buf ~= "}\n";
		auto seqId = atomicOp!"+="(tmpSeq, 1);
		auto tmpPath = p ~ ".tmp." ~ thisProcessID.to!string ~ "." ~ seqId.to!string;
		write(tmpPath, buf);
		try
			rename(tmpPath, p);
		catch (Exception)
		{
			try
				remove(tmpPath);
			catch (Exception)
			{
			}
			write(p, buf);
		}
	}
	catch (Exception e)
	{
		stderr.writeln("writeStateFile: ", e.msg);
	}
}

JSONValue repoStatusToJson(const RepoStatus st)
{
	JSONValue[] df;
	foreach (f; st.dirtyFiles)
		df ~= JSONValue(f);
	return JSONValue([
		"name": JSONValue(st.name),
		"role": JSONValue(st.role),
		"path": JSONValue(st.path),
		"remoteUrl": JSONValue(st.remoteUrl),
		"branch": JSONValue(st.branch),
		"head": JSONValue(st.head),
		"headFull": JSONValue(st.headFull),
		"nearestTag": JSONValue(st.nearestTag),
		"remoteHead": JSONValue(st.remoteHead),
		"remoteHeadFull": JSONValue(st.remoteHeadFull),
		"remoteTag": JSONValue(st.remoteTag),
		"ahead": JSONValue(st.ahead),
		"behind": JSONValue(st.behind),
		"dirty": JSONValue(st.dirty),
		"dirtyFiles": JSONValue(df),
		"locked": JSONValue(st.locked),
		"state": JSONValue(st.state),
		"lastFetchAt": JSONValue(st.lastFetchAt),
		"lastPushAt": JSONValue(st.lastPushAt),
		"lastError": JSONValue(st.lastError),
	]);
}

JSONValue reposToJson(const RepoStatus[] statuses)
{
	JSONValue[] arr;
	foreach (st; statuses)
		arr ~= repoStatusToJson(st);
	return JSONValue(arr);
}

/// Legacy compatibility payload for `/sync` endpoint.
JSONValue reposToLegacyJson(const RepoStatus[] statuses)
{
	JSONValue[] arr;
	foreach (st; statuses)
	{
		arr ~= JSONValue([
			"name": JSONValue(st.name),
			"path": JSONValue(st.path),
			"branch": JSONValue(st.branch),
			"head": JSONValue(st.head),
			"ahead": JSONValue(st.ahead),
			"behind": JSONValue(st.behind),
			"dirty": JSONValue(st.dirty),
			"state": JSONValue(st.state),
			"last_push_at": JSONValue(st.lastPushAt),
			"last_error": JSONValue(st.lastError),
		]);
	}
	return JSONValue(arr);
}

unittest
{
	import std.file : readText, rmdirRecurse, tempDir;
	import std.process : environment;

	auto tmp = buildPath(tempDir(), "arm-repos-test");
	if (exists(tmp))
		rmdirRecurse(tmp);
	mkdirRecurse(tmp);
	scope (exit)
	{
		environment.remove("AGENT_RULES_STATE_DIR");
		if (exists(tmp))
			rmdirRecurse(tmp);
	}
	environment["AGENT_RULES_STATE_DIR"] = tmp;
	RulesConfig cfg;
	cfg.ipcPort = 17395;
	cfg.autoPush = true;
	RepoStatus st;
	st.name = "dev-centr/agent-rules";
	st.path = `Z:\code\github.com\dev-centr\agent-rules`;
	st.branch = "main";
	st.head = "abc1234";
	st.state = "in-sync";
	writeStateFile(cfg, [st]);
	auto txt = readText(stateFilePath());
	assert(txt.canFind("rules-manager pid="));
	assert(txt.canFind("auto-push=true"));
	assert(txt.canFind(`repo "dev-centr/agent-rules"`));
}
