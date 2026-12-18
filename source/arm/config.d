/// Configuration for Agent Rules Manager (`$CODE_ROOT/rules-manager.config.json`).
module arm.config;

import std.conv : to;
import std.exception : enforce;
import std.file : exists, mkdirRecurse, readText, write;
import std.json;
import std.path : buildPath, dirName, expandTilde;
import std.process : environment;
import std.string : strip, toLower;

import arm.model : getBool, getLong, getStr, runQuiet;

struct RulesConfig
{
	string rulesRepoPath;
	string composedPath;
	string codeRoot;
	string activeProfile = "desktop";
	string[string] hostnameMap;
	uint debounceMs = 500;
	ushort ipcPort = 17355;
	bool autoPush = true;
	uint syncIntervalSec = 60;
	uint remoteFetchIntervalSec = 300;
	string[] syncRepos;
	string harnessMdPath;
	string agentWorkspaceRoot;
	string configPath;
}

string detectHostname()
{
	version (Windows)
	{
		auto h = environment.get("COMPUTERNAME");
		if (h.length)
			return h;
	}
	else
	{
		auto h = environment.get("HOSTNAME");
		if (h.length)
			return h;
		auto r = runQuiet(["hostname"]);
		if (r.status == 0 && r.output.strip.length)
			return r.output.strip;
	}
	return "unknown";
}

string defaultCodeRoot()
{
	foreach (k; ["CODE_ROOT", "code"])
	{
		auto e = environment.get(k, "");
		if (e.length)
			return e;
	}
	version (Windows)
	{
		if (exists(`Z:\code`))
			return `Z:\code`;
		return `C:\code`;
	}
	else
	{
		return expandTilde("~/code");
	}
}

string defaultAgentWorkspaceRoot()
{
	auto o = environment.get("AGENT_WORKSPACE_ROOT", "");
	if (o.length)
		return o;
	version (Windows)
	{
		auto local = environment.get("LOCALAPPDATA", "");
		if (local.length)
			return buildPath(local, "AgentWorkspace");
		return buildPath(environment.get("USERPROFILE", "."), "AgentWorkspace");
	}
	else
	{
		auto xdg = environment.get("XDG_DATA_HOME", "");
		if (xdg.length)
			return buildPath(xdg, "AgentWorkspace");
		return buildPath(environment.get("HOME", "."), ".local", "share", "AgentWorkspace");
	}
}

RulesConfig defaultConfig(string codeRoot)
{
	RulesConfig c;
	c.codeRoot = codeRoot;
	c.composedPath = buildPath(codeRoot, "agent-rules.composed.md");
	c.rulesRepoPath = buildPath(codeRoot, "github.com", "dev-centr", "agent-rules");
	c.harnessMdPath = buildPath(codeRoot, "harness.md");
	c.agentWorkspaceRoot = defaultAgentWorkspaceRoot();
	c.configPath = buildPath(codeRoot, "rules-manager.config.json");
	c.hostnameMap = (string[string]).init;
	return c;
}

RulesConfig loadConfig(string path)
{
	enforce(exists(path), "config not found: " ~ path);
	auto raw = readText(path);
	if (raw.length >= 1 && raw[0] == '\uFEFF')
		raw = raw[1 .. $];
	auto j = parseJSON(raw);
	auto codeRoot = getStr(j, "code_root", defaultCodeRoot());
	RulesConfig c = defaultConfig(codeRoot);
	c.configPath = path;
	auto rr = getStr(j, "rules_repo_path");
	if (rr.length)
		c.rulesRepoPath = rr;
	auto cp = getStr(j, "composed_path");
	if (cp.length)
		c.composedPath = cp;
	auto ap = getStr(j, "active_profile");
	if (ap.length)
		c.activeProfile = ap;
	auto hm = getStr(j, "harness_md_path");
	if (hm.length)
		c.harnessMdPath = hm;
	auto aw = getStr(j, "agent_workspace_root");
	if (aw.length)
		c.agentWorkspaceRoot = aw;
	auto db = getLong(j, "debounce_ms", -1);
	if (db >= 100)
		c.debounceMs = cast(uint) db;
	auto ip = getLong(j, "ipc_port", -1);
	if (ip >= 0 && ip <= 65535)
		c.ipcPort = cast(ushort) ip;
	c.autoPush = getBool(j, "auto_push", c.autoPush);
	auto si = getLong(j, "sync_interval_sec", -1);
	if (si >= 5)
		c.syncIntervalSec = cast(uint) si;
	auto rf = getLong(j, "remote_fetch_interval_sec", -1);
	if (rf >= 0)
		c.remoteFetchIntervalSec = cast(uint) rf;
	if ("sync_repos" in j && j["sync_repos"].type == JSONType.array)
	{
		foreach (item; j["sync_repos"].array)
			if (item.type == JSONType.string && item.str.length)
				c.syncRepos ~= item.str;
	}
	if ("hostname_map" in j && j["hostname_map"].type == JSONType.object)
	{
		foreach (string host, ref val; j["hostname_map"].object)
			if (val.type == JSONType.string)
				c.hostnameMap[host] = val.str;
	}
	return c;
}

RulesConfig loadOrDefaultConfig(string explicitPath = "", string codeRootOverride = "")
{
	auto cr = codeRootOverride.length ? codeRootOverride : defaultCodeRoot();
	auto path = explicitPath.length ? explicitPath : buildPath(cr, "rules-manager.config.json");
	if (exists(path))
		return loadConfig(path);
	auto cfg = defaultConfig(cr);
	cfg.configPath = path;
	return cfg;
}

void saveConfig(string path, const RulesConfig c)
{
	mkdirRecurse(dirName(path));
	JSONValue map = JSONValue.emptyObject;
	foreach (k, v; c.hostnameMap)
		map[k] = JSONValue(v);

	JSONValue[] sr;
	foreach (p; c.syncRepos)
		sr ~= JSONValue(p);

	auto root = JSONValue([
		"rules_repo_path": JSONValue(c.rulesRepoPath),
		"composed_path": JSONValue(c.composedPath),
		"code_root": JSONValue(c.codeRoot),
		"active_profile": JSONValue(c.activeProfile),
		"debounce_ms": JSONValue(c.debounceMs),
		"ipc_port": JSONValue(c.ipcPort),
		"auto_push": JSONValue(c.autoPush),
		"sync_interval_sec": JSONValue(c.syncIntervalSec),
		"remote_fetch_interval_sec": JSONValue(c.remoteFetchIntervalSec),
		"harness_md_path": JSONValue(c.harnessMdPath),
		"agent_workspace_root": JSONValue(c.agentWorkspaceRoot),
		"sync_repos": JSONValue(sr),
		"hostname_map": map,
	]);
	write(path, root.toPrettyString() ~ "\n");
}

JSONValue configToJson(const RulesConfig c)
{
	JSONValue map = JSONValue.emptyObject;
	foreach (k, v; c.hostnameMap)
		map[k] = JSONValue(v);
	JSONValue[] sr;
	foreach (p; c.syncRepos)
		sr ~= JSONValue(p);
	return JSONValue([
		"configPath": JSONValue(c.configPath),
		"codeRoot": JSONValue(c.codeRoot),
		"rulesRepoPath": JSONValue(c.rulesRepoPath),
		"composedPath": JSONValue(c.composedPath),
		"activeProfile": JSONValue(c.activeProfile),
		"debounceMs": JSONValue(c.debounceMs),
		"ipcPort": JSONValue(c.ipcPort),
		"autoPush": JSONValue(c.autoPush),
		"syncIntervalSec": JSONValue(c.syncIntervalSec),
		"remoteFetchIntervalSec": JSONValue(c.remoteFetchIntervalSec),
		"harnessMdPath": JSONValue(c.harnessMdPath),
		"agentWorkspaceRoot": JSONValue(c.agentWorkspaceRoot),
		"syncRepos": JSONValue(sr),
		"hostnameMap": map,
	]);
}

string resolveProfileId(const RulesConfig c, string hostname)
{
	auto want = hostname.toLower;
	foreach (host, profile; c.hostnameMap)
	{
		if (host.toLower == want)
			return profile;
	}
	return c.activeProfile;
}
