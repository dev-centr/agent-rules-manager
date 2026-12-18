/// AgentWorkspace & temp/spill inspector and safe scratch pruner.
module arm.workspace;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.conv : to;
import std.datetime.systime : Clock;
import std.file : dirEntries, exists, getSize, isDir, isFile, isSymlink, readText, remove, rmdirRecurse, SpanMode, timeLastModified;
import std.json;
import std.path : baseName, buildNormalizedPath, buildPath, relativePath;
import std.process : environment;
import std.string : indexOf, splitLines, strip, toLower;

import arm.model : normSlashes;
import arm.skills : resolveLinkTarget;

struct UtilityEntry
{
	string name;
	string path;
	ulong sizeBytes;
	long fileCount;
	string[] binaries;
}

struct ScratchBucket
{
	string name; // e.g. "2026-12-16" or file name
	string path;
	bool isDir;
	ulong sizeBytes;
	long fileCount;
	long ageDays;
	string modifiedAt;
}

struct SessionEntry
{
	string chatId;
	string path;
	bool hasPlanStack;
	bool hasContext;
	string planStackPreview;
	string contextPreview;
	string updatedAt;
}

struct SpillRootEntry
{
	string harness;
	string spillRoot;
	string note;
}

struct WorkspaceStatus
{
	string rootPath;
	bool rootExists;
	string linkPath;
	bool linkExists;
	bool linkIsJunction;
	string linkTarget;
	bool linkHealthy;

	UtilityEntry[] utilities;
	ScratchBucket[] scratchBuckets;
	ulong totalScratchBytes;
	long totalScratchFiles;

	SessionEntry[] sessions;
	long totalSessionCount;

	string harnessRegistryPath;
	bool harnessRegistryExists;
	SpillRootEntry[] spillRoots;
}

struct ScratchCleanResult
{
	bool ok;
	bool dryRun;
	int olderThanDays;
	string[] removed;
	ulong freedBytes;
	string[] errors;
}

string defaultWorkspaceLinkPath()
{
	auto home = environment.get("USERPROFILE", environment.get("HOME", "."));
	return buildPath(home, "AgentWorkspace");
}

WorkspaceStatus inspectWorkspace(string workspaceRoot)
{
	WorkspaceStatus ws;
	ws.rootPath = workspaceRoot.length ? buildNormalizedPath(workspaceRoot) : "";
	ws.rootExists = ws.rootPath.length > 0 && exists(ws.rootPath) && isDir(ws.rootPath);

	ws.linkPath = defaultWorkspaceLinkPath();
	ws.linkExists = exists(ws.linkPath);
	try
		ws.linkIsJunction = isSymlink(ws.linkPath);
	catch (Exception)
		ws.linkIsJunction = false;
	if (ws.linkExists)
		ws.linkTarget = resolveLinkTarget(ws.linkPath);
	ws.linkHealthy = ws.rootExists && ws.linkExists
		&& normSlashes(ws.linkTarget).toLower == normSlashes(ws.rootPath).toLower;

	if (!ws.rootExists)
		return ws;

	// 1. Utilities
	auto utilDir = buildPath(ws.rootPath, "utilities");
	if (exists(utilDir) && isDir(utilDir))
	{
		try
		{
			foreach (entry; dirEntries(utilDir, SpanMode.shallow))
			{
				if (!entry.isDir)
					continue;
				UtilityEntry u;
				u.name = baseName(entry.name);
				u.path = entry.name;
				try
				{
					foreach (f; dirEntries(entry.name, SpanMode.depth))
					{
						if (!f.isFile)
							continue;
						u.fileCount++;
						try
							u.sizeBytes += getSize(f.name);
						catch (Exception)
						{
						}
						auto bn = baseName(f.name);
						auto low = bn.toLower;
						if (low.endsWith(".exe") || low.endsWith(".ps1") || low.endsWith(".sh") || low.endsWith(".cmd"))
							u.binaries ~= bn;
					}
				}
				catch (Exception)
				{
				}
				ws.utilities ~= u;
			}
		}
		catch (Exception)
		{
		}
		ws.utilities.sort!((a, b) => a.name.toLower < b.name.toLower);
	}

	// 2. Scratch (temp/scratch/)
	auto scratchDir = buildPath(ws.rootPath, "temp", "scratch");
	if (exists(scratchDir) && isDir(scratchDir))
	{
		auto now = Clock.currTime;
		try
		{
			foreach (entry; dirEntries(scratchDir, SpanMode.shallow))
			{
				ScratchBucket b;
				b.name = baseName(entry.name);
				b.path = entry.name;
				b.isDir = entry.isDir;
				try
				{
					auto mt = timeLastModified(entry.name);
					b.modifiedAt = mt.toISOExtString();
					b.ageDays = (now - mt).total!"days";
					if (b.ageDays < 0)
						b.ageDays = 0;
				}
				catch (Exception)
				{
				}
				if (entry.isDir)
				{
					enum long maxEntriesPerBucket = 2000;
					try
					{
						long scanned;
						foreach (f; dirEntries(entry.name, SpanMode.depth))
						{
							if (scanned >= maxEntriesPerBucket)
								break;
							scanned++;
							if (!f.isFile)
								continue;
							b.fileCount++;
							try
								b.sizeBytes += getSize(f.name);
							catch (Exception)
							{
							}
						}
					}
					catch (Exception)
					{
					}
				}
				else if (entry.isFile)
				{
					b.fileCount = 1;
					try
						b.sizeBytes = getSize(entry.name);
					catch (Exception)
					{
					}
				}
				ws.totalScratchBytes += b.sizeBytes;
				ws.totalScratchFiles += b.fileCount;
				ws.scratchBuckets ~= b;
			}
		}
		catch (Exception)
		{
		}
		ws.scratchBuckets.sort!((a, b) => a.name > b.name);
	}

	// 3. Sessions (sessions/<chat-id>/{plan-stack.kdl, context.kdl})
	auto sessDir = buildPath(ws.rootPath, "sessions");
	if (exists(sessDir) && isDir(sessDir))
	{
		try
		{
			foreach (entry; dirEntries(sessDir, SpanMode.shallow))
			{
				if (!entry.isDir)
					continue;
				ws.totalSessionCount++;
				SessionEntry se;
				se.chatId = baseName(entry.name);
				se.path = entry.name;
				auto ps = buildPath(entry.name, "plan-stack.kdl");
				auto cx = buildPath(entry.name, "context.kdl");
				se.hasPlanStack = exists(ps) && isFile(ps);
				se.hasContext = exists(cx) && isFile(cx);
				try
					se.updatedAt = timeLastModified(se.hasPlanStack ? ps : entry.name).toISOExtString();
				catch (Exception)
				{
				}
				if (se.hasPlanStack)
					se.planStackPreview = readPreview(ps, 1200);
				if (se.hasContext)
					se.contextPreview = readPreview(cx, 600);
				ws.sessions ~= se;
			}
		}
		catch (Exception)
		{
		}
		ws.sessions.sort!((a, b) => a.updatedAt > b.updatedAt);
		if (ws.sessions.length > 50)
			ws.sessions = ws.sessions[0 .. 50];
	}

	// 4. Read-only harness-registry.json5 (platform spill roots)
	ws.harnessRegistryPath = buildPath(ws.rootPath, "temp", "harness-registry.json5");
	ws.harnessRegistryExists = exists(ws.harnessRegistryPath) && isFile(ws.harnessRegistryPath);
	if (ws.harnessRegistryExists)
		ws.spillRoots = parseSpillRegistry(readText(ws.harnessRegistryPath));

	return ws;
}

/// Safely prune entries inside `<workspaceRoot>/temp/scratch/` older than `olderThanDays`.
/// Never touches `utilities/`, `sessions/`, or platform spill roots.
ScratchCleanResult cleanScratchOlderThan(string workspaceRoot, int olderThanDays, bool dryRun = false)
{
	ScratchCleanResult res;
	res.dryRun = dryRun;
	res.olderThanDays = olderThanDays;

	if (olderThanDays < 1)
	{
		res.ok = false;
		res.errors ~= "olderThanDays must be >= 1 for safety.";
		return res;
	}

	auto ws = inspectWorkspace(workspaceRoot);
	auto scratchRoot = buildNormalizedPath(buildPath(workspaceRoot, "temp", "scratch"));
	if (!exists(scratchRoot) || !isDir(scratchRoot))
	{
		res.ok = true;
		return res;
	}

	foreach (b; ws.scratchBuckets)
	{
		if (b.ageDays < olderThanDays)
			continue;
		auto cand = buildNormalizedPath(b.path);
		auto rel = relativePath(cand, scratchRoot);
		if (!rel.length || rel == "." || rel.startsWith(".."))
		{
			res.errors ~= "Refused path outside temp/scratch: " ~ cand;
			continue;
		}
		if (dryRun)
		{
			res.removed ~= b.name;
			res.freedBytes += b.sizeBytes;
			continue;
		}
		try
		{
			if (b.isDir)
				rmdirRecurse(cand);
			else if (exists(cand))
				remove(cand);
			res.removed ~= b.name;
			res.freedBytes += b.sizeBytes;
		}
		catch (Exception e)
		{
			res.errors ~= b.name ~ ": " ~ e.msg;
		}
	}

	res.ok = res.errors.length == 0;
	return res;
}

private string readPreview(string path, size_t maxChars)
{
	try
	{
		auto t = readText(path).strip;
		return t.length > maxChars ? (t[0 .. maxChars] ~ "\n...") : t;
	}
	catch (Exception)
		return "";
}

/// Lightweight tolerant parser for `harness-registry.json5` spillRoots array.
SpillRootEntry[] parseSpillRegistry(string raw)
{
	SpillRootEntry[] entries;
	// Fallback line-oriented extractor handles JSON5 comments, single quotes, and unquoted keys reliably.
	bool inArray = false;
	SpillRootEntry cur;
	bool inObj = false;

	foreach (rawLine; raw.splitLines())
	{
		auto line = rawLine.strip;
		if (!line.length || line.startsWith("//") || line.startsWith("/*") || line.startsWith("*"))
			continue;
		if (line.canFind("spillRoots"))
		{
			inArray = true;
			continue;
		}
		if (!inArray)
			continue;
		if (line.startsWith("]"))
			break;
		if (line == "{")
		{
			inObj = true;
			cur = SpillRootEntry.init;
			continue;
		}
		if (line.startsWith("}"))
		{
			if (inObj && (cur.harness.length || cur.spillRoot.length))
				entries ~= cur;
			inObj = false;
			continue;
		}
		if (inObj)
		{
			auto colon = line.indexOf(':');
			if (colon > 0)
			{
				auto k = unquote(line[0 .. colon]);
				auto v = line[colon + 1 .. $].strip;
				if (v.endsWith(","))
					v = v[0 .. $ - 1].strip;
				v = unquote(v);
				if (k == "harness")
					cur.harness = v;
				else if (k == "spillRoot")
					cur.spillRoot = v;
				else if (k == "note")
					cur.note = v;
			}
		}
	}
	return entries;
}

private string unquote(string s)
{
	s = s.strip;
	if (s.length >= 2 && ((s[0] == '\'' && s[$ - 1] == '\'') || (s[0] == '"' && s[$ - 1] == '"')))
		return s[1 .. $ - 1];
	return s;
}

JSONValue workspaceToJson(const WorkspaceStatus ws)
{
	JSONValue[] utils;
	foreach (u; ws.utilities)
	{
		JSONValue[] bins;
		foreach (b; u.binaries)
			bins ~= JSONValue(b);
		utils ~= JSONValue([
			"name": JSONValue(u.name),
			"path": JSONValue(u.path),
			"sizeBytes": JSONValue(u.sizeBytes),
			"fileCount": JSONValue(u.fileCount),
			"binaries": JSONValue(bins),
		]);
	}
	JSONValue[] scratch;
	foreach (b; ws.scratchBuckets)
	{
		scratch ~= JSONValue([
			"name": JSONValue(b.name),
			"path": JSONValue(b.path),
			"isDir": JSONValue(b.isDir),
			"sizeBytes": JSONValue(b.sizeBytes),
			"fileCount": JSONValue(b.fileCount),
			"ageDays": JSONValue(b.ageDays),
			"modifiedAt": JSONValue(b.modifiedAt),
		]);
	}
	JSONValue[] sess;
	foreach (s; ws.sessions)
	{
		sess ~= JSONValue([
			"chatId": JSONValue(s.chatId),
			"path": JSONValue(s.path),
			"hasPlanStack": JSONValue(s.hasPlanStack),
			"hasContext": JSONValue(s.hasContext),
			"planStackPreview": JSONValue(s.planStackPreview),
			"contextPreview": JSONValue(s.contextPreview),
			"updatedAt": JSONValue(s.updatedAt),
		]);
	}
	JSONValue[] spill;
	foreach (sp; ws.spillRoots)
	{
		spill ~= JSONValue([
			"harness": JSONValue(sp.harness),
			"spillRoot": JSONValue(sp.spillRoot),
			"note": JSONValue(sp.note),
		]);
	}
	return JSONValue([
		"rootPath": JSONValue(ws.rootPath),
		"rootExists": JSONValue(ws.rootExists),
		"linkPath": JSONValue(ws.linkPath),
		"linkExists": JSONValue(ws.linkExists),
		"linkIsJunction": JSONValue(ws.linkIsJunction),
		"linkTarget": JSONValue(ws.linkTarget),
		"linkHealthy": JSONValue(ws.linkHealthy),
		"utilities": JSONValue(utils),
		"scratchBuckets": JSONValue(scratch),
		"totalScratchBytes": JSONValue(ws.totalScratchBytes),
		"totalScratchFiles": JSONValue(ws.totalScratchFiles),
		"sessions": JSONValue(sess),
		"totalSessionCount": JSONValue(ws.totalSessionCount),
		"harnessRegistryPath": JSONValue(ws.harnessRegistryPath),
		"harnessRegistryExists": JSONValue(ws.harnessRegistryExists),
		"spillRoots": JSONValue(spill),
	]);
}

JSONValue scratchCleanToJson(const ScratchCleanResult r)
{
	JSONValue[] rem;
	foreach (x; r.removed)
		rem ~= JSONValue(x);
	JSONValue[] errs;
	foreach (x; r.errors)
		errs ~= JSONValue(x);
	return JSONValue([
		"ok": JSONValue(r.ok),
		"dryRun": JSONValue(r.dryRun),
		"olderThanDays": JSONValue(r.olderThanDays),
		"removed": JSONValue(rem),
		"freedBytes": JSONValue(r.freedBytes),
		"errors": JSONValue(errs),
	]);
}

unittest
{
	import std.file : mkdirRecurse, write;
	import std.path : buildPath;
	import std.file : tempDir;

	auto sampleJson5 = "// comment\n{\n  spillRoots: [\n    {\n      harness: 'cursor',\n      spillRoot: '%USERPROFILE%\\\\.cursor\\\\agent-tools',\n    },\n  ],\n}\n";
	auto spill = parseSpillRegistry(sampleJson5);
	assert(spill.length == 1 && spill[0].harness == "cursor");

	auto tmp = buildPath(tempDir(), "arm-ws-test");
	if (exists(tmp))
		rmdirRecurse(tmp);
	mkdirRecurse(buildPath(tmp, "utilities", "demo"));
	mkdirRecurse(buildPath(tmp, "temp", "scratch", "2026-01-01"));
	write(buildPath(tmp, "utilities", "demo", "tool.exe"), "bin");
	write(buildPath(tmp, "temp", "scratch", "2026-01-01", "note.txt"), "scratch");
	scope (exit)
		if (exists(tmp))
			rmdirRecurse(tmp);

	auto ws = inspectWorkspace(tmp);
	assert(ws.rootExists);
	assert(ws.utilities.length == 1);
	assert(ws.scratchBuckets.length == 1);
	auto dry = cleanScratchOlderThan(tmp, 1, true);
	assert(dry.ok);
}
