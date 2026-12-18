/// Marker-aware composition of user.md / RULES.md + profile overlay.
module arm.compose;

import std.exception : enforce;
import std.file : exists, mkdirRecurse, readText, write;
import std.json;
import std.path : buildPath, dirName;
import std.string : strip;

import arm.config : RulesConfig, resolveProfileId;
import arm.markers : composeDocument, fillConstants, parseComposed;

struct ComposeResult
{
	string composedPath;
	string profileId;
	string globalPath;
	string overlayPath;
}

/// Prefer `user.md` (modern harness-neutral layout), falling back to legacy `RULES.md`.
string resolveGlobalSourcePath(string repoPath)
{
	auto userMd = buildPath(repoPath, "user.md");
	if (exists(userMd))
		return userMd;
	return buildPath(repoPath, "RULES.md");
}

string[string] loadProfileConstants(string repoPath, string profileId)
{
	import std.regex : matchAll, regex;

	string[string] constants;
	auto path = buildPath(repoPath, "profiles", profileId ~ ".md");
	if (!exists(path))
		return constants;

	auto text = readText(path);
	auto re = regex(`(?m)^\s*([A-Z_]+)\s*=\s*([^\n#]+)`);
	foreach (m; matchAll(text, re))
	{
		auto v = m[2].strip;
		if (v.length >= 2 && v[0] == '`' && v[$ - 1] == '`')
			v = v[1 .. $ - 1];
		constants[m[1]] = v.strip;
	}
	return constants;
}

string readOverlay(string repoPath, string profileId)
{
	auto path = buildPath(repoPath, "profiles", profileId ~ ".overlay.md");
	if (!exists(path))
		return "- (no machine overlay yet)";
	return readText(path);
}

ComposeResult composeOnce(const RulesConfig cfg, string hostname)
{
	auto profileId = resolveProfileId(cfg, hostname);
	auto globalPath = resolveGlobalSourcePath(cfg.rulesRepoPath);
	enforce(exists(globalPath), "user.md / RULES.md missing in rules repo: " ~ globalPath);

	auto constants = loadProfileConstants(cfg.rulesRepoPath, profileId);
	if ("CODE_ROOT" !in constants && cfg.codeRoot.length)
		constants["CODE_ROOT"] = cfg.codeRoot;

	auto globalBody = fillConstants(readText(globalPath), constants);
	auto machineBody = readOverlay(cfg.rulesRepoPath, profileId);
	auto doc = composeDocument(globalBody, machineBody);

	mkdirRecurse(dirName(cfg.composedPath));
	write(cfg.composedPath, doc);

	ComposeResult r;
	r.composedPath = cfg.composedPath;
	r.profileId = profileId;
	r.globalPath = globalPath;
	r.overlayPath = buildPath(cfg.rulesRepoPath, "profiles", profileId ~ ".overlay.md");
	return r;
}

void patchGlobalFromComposed(const RulesConfig cfg, string composedText)
{
	auto sections = parseComposed(composedText);
	enforce(exists(cfg.rulesRepoPath), "rules repo path missing");
	auto globalPath = resolveGlobalSourcePath(cfg.rulesRepoPath);
	write(globalPath, sections.globalBody ~ "\n");
}

void patchMachineFromComposed(const RulesConfig cfg, string hostname, string composedText)
{
	auto sections = parseComposed(composedText);
	auto profileId = resolveProfileId(cfg, hostname);
	auto overlayPath = buildPath(cfg.rulesRepoPath, "profiles", profileId ~ ".overlay.md");
	mkdirRecurse(dirName(overlayPath));
	write(overlayPath, sections.machineBody ~ "\n");
}

JSONValue composeResultToJson(const ComposeResult r)
{
	return JSONValue([
		"ok": JSONValue(true),
		"composedPath": JSONValue(r.composedPath),
		"profile": JSONValue(r.profileId),
		"globalPath": JSONValue(r.globalPath),
		"overlayPath": JSONValue(r.overlayPath),
	]);
}
