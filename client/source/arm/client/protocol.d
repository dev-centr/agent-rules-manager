/// Shared constants and helpers for the Agent Rules Manager v1 local API.
module arm.client.protocol;

import std.path : buildPath;
import std.process : environment;
import std.string : strip;

/// API generation.
enum int apiVersion = 1;

/// Package and CLI version, read from the repo-root `VERSION` file at compile time.
enum string armVersion = import("VERSION").strip;

/// Default loopback HTTP + SSE port (matches legacy rulesd port 17355).
enum ushort defaultHttpPort = 17355;

/// Required header on mutating /v1/ HTTP requests (DNS-rebinding / CSRF guard).
enum string clientHeader = "X-Agent-Rules-Client";

/// Per-user state directory. `AGENT_RULES_STATE_DIR` (or `RULES_MANAGER_STATE_DIR`) overrides it.
string stateDir()
{
	auto o = environment.get("AGENT_RULES_STATE_DIR", "");
	if (!o.length)
		o = environment.get("RULES_MANAGER_STATE_DIR", "");
	if (o.length)
		return o;
	version (Windows)
	{
		auto base = environment.get("LOCALAPPDATA", "");
		if (!base.length)
			base = buildPath(environment.get("USERPROFILE", "."), "AppData", "Local");
		return buildPath(base, "DevCentr", "RulesManager");
	}
	else
	{
		auto xdg = environment.get("XDG_STATE_HOME", "");
		if (xdg.length)
			return buildPath(xdg, "devcentr", "rules-manager");
		return buildPath(environment.get("HOME", "."), ".local", "state", "devcentr", "rules-manager");
	}
}

/// Local IPC address: a named pipe on Windows, a Unix domain socket elsewhere.
/// `AGENT_RULES_PIPE` overrides it.
string ipcAddress()
{
	auto o = environment.get("AGENT_RULES_PIPE", "");
	version (Windows)
	{
		if (o.length)
			return o.length > 2 && o[0 .. 2] == `\\` ? o : `\\.\pipe\` ~ o;
		auto user = sanitize(environment.get("USERNAME", "user"));
		return `\\.\pipe\agent-rules-v1-` ~ user;
	}
	else
	{
		if (o.length)
			return o;
		auto rt = environment.get("XDG_RUNTIME_DIR", "");
		if (rt.length)
			return buildPath(rt, "agent-rules-v1.sock");
		return buildPath(stateDir(), "agent-rules-v1.sock");
	}
}

/// Loopback HTTP port. `AGENT_RULES_HTTP_PORT` (or `RULESD_PORT`) overrides it; `0` disables HTTP.
ushort httpPort()
{
	import std.conv : to;

	auto o = environment.get("AGENT_RULES_HTTP_PORT", "");
	if (!o.length)
		o = environment.get("RULESD_PORT", "");
	if (o.length)
	{
		try
			return o.to!ushort;
		catch (Exception)
		{
		}
	}
	return defaultHttpPort;
}

/// Lower-case and replace anything outside `[a-z0-9._-]` with `-`.
string sanitize(string s) pure @safe
{
	import std.ascii : isAlphaNum, toLower;

	char[] o;
	foreach (char c; s)
	{
		if (isAlphaNum(c) || c == '.' || c == '_' || c == '-')
			o ~= toLower(c);
		else
			o ~= '-';
	}
	return o.length ? o.idup : "_";
}

unittest
{
	assert(sanitize("Fix/Nav Bar") == "fix-nav-bar");
	assert(armVersion.length >= 5);
	assert(armVersion[0] >= '0' && armVersion[0] <= '9');
}
