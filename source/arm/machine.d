/// Deterministic, UTF-8 (no BOM), idempotent `$CODE_ROOT/machine.md` sanitizer and `github-access` upserter.
module arm.machine;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.array : appender, join, replace, split;
import std.conv : to;
import std.file : exists, isFile, mkdirRecurse, readText, write;
import std.json;
import std.path : dirName;
import std.string : indexOf, splitLines, strip, toLower;

import arm.model : isoNow;

struct GithubAccessRecord
{
	string repo;
	string perm;
	string fork;
	string defaultBranch;
	string protected_;
	string route;
	string checked;
}

struct MachineSanitizeResult
{
	string path;
	bool changed;
	int duplicateBlocksRemoved;
	int duplicateRowsRemoved;
	int mojibakeFixed;
	int uniqueRepoCount;
}

/// Repair common PowerShell 5.1 double-encoded UTF-8 mojibake sequences.
string fixKnownMojibake(string input, out int replacements) @safe
{
	static immutable string[2][] pairs = [
		// Double-encoded UTF-8 sequences written via hex string literals so source stays mojibake-guard clean.
		[x"C3 83 C2 A2 C3 A2 E2 80 9A C2 AC C3 A2 E2 82 AC", "—"],
		[x"C3 83 C2 A2 C3 A2 E2 80 9A C2 AC C3 82 C2 A6", "…"],
		[x"C3 83 C2 A2 C3 A2 E2 80 9A C2 AC C3 85 E2 80 9C", "“"],
		[x"C3 83 C2 A2 C3 A2 E2 80 9A C2 AC C3 82 C2 9D", "”"],
		[x"C3 83 C2 A2 C3 A2 E2 80 9A C2 AC C3 A2 E2 80 9E C2 A2", "’"],
		[x"C3 A2 E2 82 AC E2 80 9D", "—"],
		[x"C3 A2 E2 82 AC E2 80 9C", "–"],
		[x"C3 A2 E2 82 AC C2 A6", "…"],
		[x"C3 A2 E2 82 AC C5 93", "“"],
		[x"C3 A2 E2 82 AC C2 9D", "”"],
		[x"C3 A2 E2 82 AC E2 84 A2", "’"],
	];

	string s = input;
	replacements = 0;
	foreach (pair; pairs)
	{
		size_t pos = 0;
		while (true)
		{
			auto idx = s.indexOf(pair[0], pos);
			if (idx < 0)
				break;
			s = s[0 .. idx] ~ pair[1] ~ s[idx + pair[0].length .. $];
			replacements++;
			pos = idx + pair[1].length;
		}
	}
	return s;
}

private long parseCounterFromLine(string line) @safe
{
	auto idx = line.toLower.indexOf("(counter:");
	if (idx < 0)
		return 0;
	auto rest = line[idx + 9 .. $].strip;
	size_t n = 0;
	while (n < rest.length && rest[n] >= '0' && rest[n] <= '9')
		n++;
	if (n == 0)
		return 0;
	try
		return rest[0 .. n].to!long;
	catch (Exception)
		return 0;
}

private bool isSpliceArtifactLine(string line) @safe pure
{
	auto t = line.strip;
	return t.canFind("$([int]") || t.canFind(".Groups[1].Value");
}

private string[] splitJammedTableRows(string line) @safe
{
	auto trimmed = line.strip;
	if (!trimmed.startsWith("|"))
		return [trimmed];
	// Split lines where two markdown rows were jammed together (`... | | owner/repo | ...`)
	auto parts = trimmed.split("| |");
	if (parts.length <= 1)
		return [trimmed];
	string[] outRows;
	foreach (i, p; parts)
	{
		auto seg = p.strip;
		if (!seg.length)
			continue;
		if (i > 0 && !seg.startsWith("|"))
			seg = "| " ~ seg;
		if (i + 1 < parts.length && !seg.endsWith("|"))
			seg ~= " |";
		outRows ~= seg;
	}
	return outRows;
}

private bool parseTableRow(string line, string fallbackChecked, out GithubAccessRecord rec) @safe
{
	auto t = line.strip;
	if (!t.startsWith("|"))
		return false;
	auto inner = t[1 .. $];
	if (inner.endsWith("|"))
		inner = inner[0 .. $ - 1];
	auto cols = inner.split("|");
	if (cols.length < 6)
		return false;
	auto repo = cols[0].strip;
	if (!repo.length || repo.toLower == "repo")
		return false;
	// Skip separator rows like `|---|---|...`
	bool allSep = true;
	foreach (c; repo)
	{
		if (c != '-' && c != ':' && c != ' ')
		{
			allSep = false;
			break;
		}
	}
	if (allSep || !repo.canFind("/"))
		return false;

	rec.repo = repo;
	rec.perm = cols[1].strip;
	rec.fork = cols[2].strip;
	rec.defaultBranch = cols[3].strip;
	rec.protected_ = cols[4].strip;
	rec.route = cols[5].strip;
	rec.checked = (cols.length >= 7 && cols[6].strip.length) ? cols[6].strip : fallbackChecked;
	return true;
}

private string formatGithubAccessRow(const GithubAccessRecord r) @safe pure
{
	return "| " ~ r.repo ~ " | " ~ r.perm ~ " | " ~ r.fork ~ " | " ~ r.defaultBranch
		~ " | " ~ r.protected_ ~ " | " ~ r.route ~ " | " ~ r.checked ~ " |";
}

private bool isNewerTimestamp(string candidate, string existing) @safe pure
{
	auto c = candidate.strip;
	auto e = existing.strip;
	if (!e.length)
		return c.length > 0;
	if (!c.length)
		return false;
	// Compare ISO-8601 date prefix first when one is date-only and the other has time
	return c > e;
}

private void mergeGithubAccessRecord(
	ref GithubAccessRecord[string] byRepo,
	ref string[] repoOrder,
	const GithubAccessRecord rec,
	ref int dupCount
) @safe
{
	auto key = rec.repo.toLower;
	if (auto prev = key in byRepo)
	{
		dupCount++;
		if (isNewerTimestamp(rec.checked, prev.checked))
			*prev = rec;
		else if (!prev.checked.length && rec.checked.length)
			*prev = rec;
	}
	else
	{
		byRepo[key] = rec;
		repoOrder ~= key;
	}
}

private string renderGithubAccessBlock(
	string lastChecked,
	string identity,
	long counter,
	const GithubAccessRecord[string] byRepo,
	const string[] repoOrder
)
{
	auto buf = appender!string();
	buf.put("<!-- github-access:begin -->\n");
	buf.put("Last checked: " ~ (lastChecked.length ? lastChecked : isoNow()) ~ "\n");
	if (identity.length)
		buf.put("Identity: " ~ identity ~ " (counter: " ~ (counter > 0 ? counter : 1).to!string ~ ")\n\n");
	else
		buf.put("Identity: unknown (counter: " ~ (counter > 0 ? counter : 1).to!string ~ ")\n\n");
	buf.put("| Repo | Perm | Fork | Default | Protected | Route | Checked |\n");
	buf.put("| --- | --- | --- | --- | --- | --- | --- |\n");
	foreach (key; repoOrder)
	{
		if (auto p = key in byRepo)
			buf.put(formatGithubAccessRow(*p) ~ "\n");
	}
	buf.put("<!-- github-access:end -->");
	return buf.data;
}

private string extractHiveWatchLastChecked(string block) @safe
{
	foreach (raw; block.splitLines())
	{
		auto t = raw.strip;
		auto idx = t.indexOf("Last checked:**");
		if (idx >= 0)
			return t[idx + 15 .. $].strip;
		if (t.startsWith("Last checked:"))
			return t[13 .. $].strip;
	}
	return "";
}

private bool isGithubAccessBegin(string line) @safe pure
{
	auto t = line.strip.toLower;
	return t.startsWith("<!-- github-access") && t.endsWith(":begin -->");
}

private bool isGithubAccessEnd(string line) @safe pure
{
	auto t = line.strip.toLower;
	return t.startsWith("<!-- github-access") && t.endsWith(":end -->");
}

private struct ParsedMachineDoc
{
	string cleanedText;
	bool hadHiveWatch;
	string bestHiveWatchBlock;
	string bestHiveWatchChecked;
	bool hadGithubAccess;
	string ghLastChecked;
	string ghIdentity;
	long ghCounter;
	GithubAccessRecord[string] byRepo;
	string[] repoOrder;
	string[] bodyLines;
	int dupBlocks;
	int dupRows;
	int mojibakeFixed;
}

private ParsedMachineDoc parseAndDedupeMachine(string raw)
{
	ParsedMachineDoc doc;
	auto fixed = fixKnownMojibake(raw, doc.mojibakeFixed);
	if (fixed.length >= 3 && fixed[0] == '\xEF' && fixed[1] == '\xBB' && fixed[2] == '\xBF')
	{
		fixed = fixed[3 .. $];
		doc.mojibakeFixed++;
	}
	auto lines = fixed.replace("\r\n", "\n").replace("\r", "\n").splitLines();

	bool inHive = false;
	string[] curHive;
	bool inGh = false;
	string curGhLastChecked;
	bool sawMainTitle = false;
	bool[string] seenSectionHeadingKeys;
	bool skippingDupSection = false;

	void finalizeHive()
	{
		auto block = curHive.join("\n").strip;
		curHive = null;
		inHive = false;
		if (!block.length)
			return;
		auto ts = extractHiveWatchLastChecked(block);
		if (!doc.hadHiveWatch)
		{
			doc.hadHiveWatch = true;
			doc.bestHiveWatchBlock = block;
			doc.bestHiveWatchChecked = ts;
		}
		else
		{
			doc.dupBlocks++;
			if (isNewerTimestamp(ts, doc.bestHiveWatchChecked))
			{
				doc.bestHiveWatchBlock = block;
				doc.bestHiveWatchChecked = ts;
			}
		}
	}

	foreach (rawLine; lines)
	{
		auto t = rawLine.strip;

		// Handle spliced lines (`...older shell..Groups[1].Value + 1))" `)
		if (isSpliceArtifactLine(rawLine))
		{
			doc.dupBlocks++;
			continue;
		}

		// Handle nested `# Machine (workstation)` header
		if (t == "# Machine (workstation)" || t.startsWith("# Machine (workstation"))
		{
			if (inGh)
				inGh = false;
			if (!sawMainTitle)
			{
				sawMainTitle = true;
				doc.bodyLines ~= rawLine;
			}
			else
			{
				doc.dupBlocks++;
			}
			continue;
		}

		if (t.toLower == "<!-- hive-watch:begin -->")
		{
			if (inGh)
				inGh = false;
			skippingDupSection = false;
			inHive = true;
			curHive = [rawLine];
			continue;
		}
		if (inHive)
		{
			curHive ~= rawLine;
			if (t.toLower == "<!-- hive-watch:end -->")
				finalizeHive();
			continue;
		}

		if (isGithubAccessBegin(rawLine))
		{
			skippingDupSection = false;
			if (doc.hadGithubAccess)
				doc.dupBlocks++;
			doc.hadGithubAccess = true;
			inGh = true;
			curGhLastChecked = "";
			continue;
		}
		if (!inGh && isGithubAccessEnd(rawLine))
		{
			doc.dupBlocks++;
			continue;
		}
		if (inGh)
		{
			if (isGithubAccessEnd(rawLine))
			{
				inGh = false;
				curGhLastChecked = "";
				continue;
			}
			if (t.toLower.startsWith("last checked:"))
			{
				auto ts = t[13 .. $].strip;
				curGhLastChecked = ts;
				if (isNewerTimestamp(ts, doc.ghLastChecked))
					doc.ghLastChecked = ts;
				continue;
			}
			if (t.toLower.startsWith("identity:"))
			{
				auto idPart = t[9 .. $].strip;
				auto cIdx = idPart.toLower.indexOf("(counter:");
				auto idName = (cIdx >= 0 ? idPart[0 .. cIdx] : idPart).strip;
				if (idName.length && idName.toLower != "verified through gh")
					doc.ghIdentity = idName;
				auto cnt = parseCounterFromLine(idPart);
				if (cnt > doc.ghCounter)
					doc.ghCounter = cnt;
				continue;
			}
			if (t.startsWith("|"))
			{
				foreach (piece; splitJammedTableRows(rawLine))
				{
					GithubAccessRecord rec;
					if (parseTableRow(piece, curGhLastChecked, rec))
						mergeGithubAccessRecord(doc.byRepo, doc.repoOrder, rec, doc.dupRows);
				}
				continue;
			}
			continue;
		}

		// Outside managed blocks: rescue any orphaned table rows from a spliced `github-access` section
		if (t.startsWith("|"))
		{
			GithubAccessRecord rec;
			bool foundAny = false;
			foreach (piece; splitJammedTableRows(rawLine))
			{
				if (parseTableRow(piece, doc.ghLastChecked, rec))
				{
					mergeGithubAccessRecord(doc.byRepo, doc.repoOrder, rec, doc.dupRows);
					doc.hadGithubAccess = true;
					foundAny = true;
				}
			}
			if (foundAny || t.toLower.startsWith("| repo |") || t.startsWith("|---") || t.startsWith("| ---"))
				continue;
		}

		// Deduplicate exact repeated `## Bitwarden CLI` and `## Tool inventory: <timestamp>` headings
		if (t.startsWith("## "))
		{
			auto headingKey = t.toLower;
			bool dedupeHeading = (headingKey == "## bitwarden cli" || headingKey.startsWith("## tool inventory:"));
			if (dedupeHeading)
			{
				if (headingKey in seenSectionHeadingKeys)
				{
					skippingDupSection = true;
					doc.dupBlocks++;
					continue;
				}
				seenSectionHeadingKeys[headingKey] = true;
			}
			skippingDupSection = false;
		}

		if (skippingDupSection)
			continue;

		doc.bodyLines ~= rawLine;
	}

	if (inHive)
		finalizeHive();

	// Assemble clean canonical document:
	// 1) `# Machine (workstation)`
	// 2) `<!-- hive-watch:begin/end -->` (if present)
	// 3) Remaining sections (with `<!-- github-access:begin/end -->` placed once cleanly before tail sections or at end)
	auto outBuf = appender!string();
	bool emittedTitle = false;
	bool emittedHive = false;
	bool emittedGh = false;

	// Strip excessive blank lines from bodyLines while keeping structure
	string[] trimmedBody;
	bool prevBlank = false;
	foreach (ln; doc.bodyLines)
	{
		bool blank = ln.strip.length == 0;
		if (blank && prevBlank)
			continue;
		trimmedBody ~= ln;
		prevBlank = blank;
	}
	while (trimmedBody.length && trimmedBody[$ - 1].strip.length == 0)
		trimmedBody = trimmedBody[0 .. $ - 1];

	foreach (ln; trimmedBody)
	{
		auto t = ln.strip;
		if (!emittedTitle && t.startsWith("# Machine"))
		{
			outBuf.put(ln ~ "\n");
			emittedTitle = true;
			if (doc.hadHiveWatch)
			{
				outBuf.put("\n" ~ doc.bestHiveWatchBlock ~ "\n");
				emittedHive = true;
			}
			continue;
		}
		if (!emittedGh && doc.hadGithubAccess && t.startsWith("## Tool inventory:"))
		{
			outBuf.put("\n" ~ renderGithubAccessBlock(doc.ghLastChecked, doc.ghIdentity, doc.ghCounter, doc.byRepo, doc.repoOrder) ~ "\n\n");
			emittedGh = true;
		}
		outBuf.put(ln ~ "\n");
	}
	if (!emittedTitle)
	{
		string head = "# Machine (workstation)\n";
		if (doc.hadHiveWatch && !emittedHive)
		{
			head ~= "\n" ~ doc.bestHiveWatchBlock ~ "\n";
			emittedHive = true;
		}
		auto prev = outBuf.data;
		outBuf = appender!string();
		outBuf.put(head ~ prev);
	}
	if (doc.hadHiveWatch && !emittedHive)
		outBuf.put("\n" ~ doc.bestHiveWatchBlock ~ "\n");
	if (doc.hadGithubAccess && !emittedGh)
		outBuf.put("\n" ~ renderGithubAccessBlock(doc.ghLastChecked, doc.ghIdentity, doc.ghCounter, doc.byRepo, doc.repoOrder) ~ "\n");

	// Collapse triple+ blank lines globally
	auto assembled = outBuf.data;
	while (assembled.canFind("\n\n\n"))
		assembled = assembled.replace("\n\n\n", "\n\n");
	if (!assembled.endsWith("\n"))
		assembled ~= "\n";
	doc.cleanedText = assembled;
	return doc;
}

/// Sanitize and deduplicate `$CODE_ROOT/machine.md` deterministically (UTF-8, no BOM).
MachineSanitizeResult sanitizeMachineMd(string machineMdPath, bool dryRun = false)
{
	MachineSanitizeResult res;
	res.path = machineMdPath;
	if (!exists(machineMdPath) || !isFile(machineMdPath))
		return res;

	auto raw = readText(machineMdPath);
	auto doc = parseAndDedupeMachine(raw);
	res.duplicateBlocksRemoved = doc.dupBlocks;
	res.duplicateRowsRemoved = doc.dupRows;
	res.mojibakeFixed = doc.mojibakeFixed;
	res.uniqueRepoCount = cast(int) doc.repoOrder.length;
	res.changed = (doc.cleanedText != raw.replace("\r\n", "\n").replace("\r", "\n"));

	if (res.changed && !dryRun)
		write(machineMdPath, doc.cleanedText);
	return res;
}

/// Idempotently upsert one `owner/repo` row into the single canonical `<!-- github-access:begin/end -->` block.
MachineSanitizeResult upsertGithubAccessRow(
	string machineMdPath,
	const GithubAccessRecord rec,
	string identity = "",
	string lastChecked = ""
)
{
	MachineSanitizeResult res;
	res.path = machineMdPath;
	string raw = (exists(machineMdPath) && isFile(machineMdPath)) ? readText(machineMdPath) : "# Machine (workstation)\n";
	auto doc = parseAndDedupeMachine(raw);

	doc.hadGithubAccess = true;
	auto ts = lastChecked.length ? lastChecked : (rec.checked.length ? rec.checked : isoNow());
	doc.ghLastChecked = ts;
	if (identity.length)
		doc.ghIdentity = identity;
	doc.ghCounter = doc.ghCounter + 1;

	GithubAccessRecord effective = rec;
	if (!effective.checked.length)
		effective.checked = ts;
	auto key = effective.repo.toLower;
	if (auto prev = key in doc.byRepo)
		*prev = effective;
	else
	{
		doc.byRepo[key] = effective;
		doc.repoOrder ~= key;
	}

	// Re-render cleanly through parseAndDedupeMachine? No, substitute the single block directly.
	auto newBlock = renderGithubAccessBlock(doc.ghLastChecked, doc.ghIdentity, doc.ghCounter, doc.byRepo, doc.repoOrder);
	auto text = doc.cleanedText;
	auto bIdx = text.indexOf("<!-- github-access:begin -->");
	auto eIdx = text.indexOf("<!-- github-access:end -->");
	string finalDoc;
	if (bIdx >= 0 && eIdx > bIdx)
		finalDoc = text[0 .. bIdx] ~ newBlock ~ text[eIdx + "<!-- github-access:end -->".length .. $];
	else
		finalDoc = text.strip ~ "\n\n" ~ newBlock ~ "\n";

	while (finalDoc.canFind("\n\n\n"))
		finalDoc = finalDoc.replace("\n\n\n", "\n\n");
	if (!finalDoc.endsWith("\n"))
		finalDoc ~= "\n";

	res.duplicateBlocksRemoved = doc.dupBlocks;
	res.duplicateRowsRemoved = doc.dupRows;
	res.mojibakeFixed = doc.mojibakeFixed;
	res.uniqueRepoCount = cast(int) doc.repoOrder.length;
	res.changed = (finalDoc != raw.replace("\r\n", "\n").replace("\r", "\n"));

	if (res.changed)
	{
		mkdirRecurse(dirName(machineMdPath));
		write(machineMdPath, finalDoc);
	}
	return res;
}

JSONValue sanitizeResultToJson(const MachineSanitizeResult r)
{
	return JSONValue([
		"path": JSONValue(r.path),
		"changed": JSONValue(r.changed),
		"duplicateBlocksRemoved": JSONValue(r.duplicateBlocksRemoved),
		"duplicateRowsRemoved": JSONValue(r.duplicateRowsRemoved),
		"mojibakeFixed": JSONValue(r.mojibakeFixed),
		"uniqueRepoCount": JSONValue(r.uniqueRepoCount),
	]);
}

unittest
{
	import std.file : rmdirRecurse, tempDir;
	import std.path : buildPath;

	auto root = buildPath(tempDir(), "arm-machine-sanitize-test");
	if (exists(root))
		rmdirRecurse(root);
	mkdirRecurse(root);
	scope (exit)
		if (exists(root))
			rmdirRecurse(root);

	auto path = buildPath(root, "machine.md");
	// Reproduce the exact 2026-09-30 splice + mojibake + jammed row + scoped block
	string broken = "# Machine (workstation)\n\n"
		~ "<!-- hive-watch:begin -->\n## Hive remotes (hive-watch)\n- **Last checked:** 2026-08-28T11:05:55Z\n- **Tool:** https://example.test "
		~ x"C3 83 C2 A2 C3 A2 E2 80 9A C2 AC C3 A2 E2 82 AC 20"
		~ "daily\n<!-- hive-watch:end -->\n\n"
		~ "## Bitwarden CLI\n- line 1\n\n"
		~ "<!-- github-access:begin -->\nLast checked: 2026-09-30T17:35:00-05:00\n \"Identity: AMDphreak (counter: $([int]# Machine (workstation)\n\n"
		~ "<!-- hive-watch:begin -->\n## Hive remotes (hive-watch)\n- **Last checked:** 2026-08-28T11:05:55Z\n<!-- hive-watch:end -->\n\n"
		~ "## Bitwarden CLI\n- line 1\n\n"
		~ "<!-- github-access:begin -->\nLast checked: 2026-12-26T01:30:00-06:00\nIdentity: AMDphreak (counter: 79)\n\n"
		~ "| Repo | Perm | Fork | Default | Protected | Route | Checked |\n|---|---|---|---|---|---|---|\n"
		~ "| dev-centr/docs | ADMIN | false | main | false | direct_push | 2026-09-15 | | Desktop-Tooling/docs | ADMIN | false | main | false | direct_push | 2026-09-15 |\n"
		~ "| dev-centr/docs | ADMIN | false | main | false | direct_push | 2026-12-31 |\n"
		~ "<!-- github-access:end -->\n\n"
		~ "## Tool inventory: 2026-09-08T10:22:00Z\nNotes:\n- old shell..Groups[1].Value + 1))\" \n\n"
		~ "| dev-centr/keyward | ADMIN | false | main | false | direct_push | 2026-12-31 |\n"
		~ "<!-- github-access:end -->\n\n"
		~ "<!-- github-access:contrast-wave:begin -->\nLast checked: 2026-11-07T23:20:47Z\nIdentity: verified through gh\n"
		~ "| Repo | Perm | Fork | Default | Protected | Route |\n| --- | --- | --- | --- | --- | --- |\n"
		~ "| antora-supplemental/facto-stack | ADMIN | false | main | false | direct_push |\n"
		~ "<!-- github-access:contrast-wave:end -->\n\n"
		~ "## Tool inventory: 2026-12-31\n- bun 1.5.0\n";

	write(path, broken);
	auto r1 = sanitizeMachineMd(path);
	assert(r1.changed);
	assert(r1.uniqueRepoCount == 4); // dev-centr/docs, Desktop-Tooling/docs, dev-centr/keyward, facto-stack
	assert(r1.mojibakeFixed >= 1);
	auto cleaned = readText(path);
	assert(!cleaned.canFind(x"C3 83 C2 A2"));
	assert(!cleaned.canFind("$([int]"));
	assert(!cleaned.canFind("Groups[1]"));
	assert(!cleaned.canFind("contrast-wave"));
	assert(cleaned.canFind("2026-12-31"));
	assert(cleaned.canFind("antora-supplemental/facto-stack"));
	assert(cleaned.canFind("Desktop-Tooling/docs"));
	assert(cleaned.canFind("## Tool inventory: 2026-12-31"));

	// Running sanitize a second time must be a no-op
	auto r2 = sanitizeMachineMd(path);
	assert(!r2.changed);

	// Upserting the same repo twice must be idempotent (uniqueRepoCount stays 4, counter increments cleanly)
	GithubAccessRecord rec = GithubAccessRecord("dev-centr/docs", "ADMIN", "false", "main", "false", "direct_push", "2026-12-31T09:00:00-06:00");
	auto u1 = upsertGithubAccessRow(path, rec, "AMDphreak", "2026-12-31T09:00:00-06:00");
	assert(u1.uniqueRepoCount == 4);
	auto u2 = upsertGithubAccessRow(path, rec, "AMDphreak", "2026-12-31T09:01:00-06:00");
	assert(u2.uniqueRepoCount == 4);
	auto after = readText(path);
	assert(after.canFind("(counter: 81)"));
	assert(!sanitizeMachineMd(path).changed);
}
