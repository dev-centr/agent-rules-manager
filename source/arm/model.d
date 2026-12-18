/// Shared data helpers, error codes, and silent subprocess execution.
module arm.model;

import std.datetime.systime : Clock, SysTime;
import std.json;
import std.process : Config, environment, execute;
import std.string : strip;

/// JSON-RPC / domain error codes.
enum ErrCode : long
{
	parse = -32700,
	invalidRequest = -32600,
	methodNotFound = -32601,
	invalidParams = -32602,
	domain = -32000,
	notFound = -32004,
	conflict = -32009,
	guardBlocked = -32010,
}

class RpcError : Exception
{
	long code;

	this(long code, string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
		this.code = code;
	}
}

long nowMs()
{
	return Clock.currTime.toUnixTime!long() * 1000;
}

string iso(long ms)
{
	return SysTime.fromUnixTime(ms / 1000).toISOExtString();
}

string isoNow()
{
	return Clock.currTime.toISOExtString();
}

string getStr(const JSONValue j, string key, string def = "")
{
	if (j.type != JSONType.object)
		return def;
	if (auto p = key in j.object)
		if (p.type == JSONType.string)
			return p.str;
	return def;
}

long getLong(const JSONValue j, string key, long def = 0)
{
	if (j.type != JSONType.object)
		return def;
	if (auto p = key in j.object)
	{
		if (p.type == JSONType.integer)
			return p.integer;
		if (p.type == JSONType.uinteger)
			return cast(long) p.uinteger;
	}
	return def;
}

bool getBool(const JSONValue j, string key, bool def = false)
{
	if (j.type != JSONType.object)
		return def;
	if (auto p = key in j.object)
	{
		if (p.type == JSONType.true_)
			return true;
		if (p.type == JSONType.false_)
			return false;
	}
	return def;
}

struct CmdResult
{
	int status;
	string output;
}

/// Execute an external command headlessly (zero console window flash on Windows).
CmdResult runQuiet(string[] argv, string workDir = "")
{
	CmdResult res;
	try
	{
		auto r = execute(argv, null, Config.suppressConsole, size_t.max, workDir.length ? workDir : null);
		res.status = r.status;
		res.output = r.output;
	}
	catch (Exception e)
	{
		res.status = -1;
		res.output = e.msg;
	}
	return res;
}

/// Execute a git command in `repo` headlessly.
CmdResult runGit(string repo, string[] args)
{
	return runQuiet(["git", "-C", repo] ~ args);
}

/// Normalize Windows/POSIX slashes for path comparisons.
string normSlashes(string p) pure @safe
{
	import std.array : replace;

	return p.replace("\\", "/");
}

/// Expand `%VAR%`, `$VAR`, and leading `~` in harness/config paths.
string expandUserPath(string raw, string codeRoot = "", string rulesRepo = "")
{
	import std.array : replace;
	import std.path : buildPath;
	import std.string : startsWith;

	auto s = raw.strip;
	if (!s.length)
		return "";
	if (s.length >= 2 && s[0] == '`' && s[$ - 1] == '`')
		s = s[1 .. $ - 1].strip;

	auto home = environment.get("USERPROFILE", environment.get("HOME", ""));
	auto localApp = environment.get("LOCALAPPDATA", home.length ? buildPath(home, "AppData", "Local") : "");
	auto appData = environment.get("APPDATA", home.length ? buildPath(home, "AppData", "Roaming") : "");

	if (codeRoot.length)
	{
		s = s.replace("$CODE_ROOT", codeRoot).replace("%CODE_ROOT%", codeRoot).replace("%code%", codeRoot);
	}
	if (rulesRepo.length)
	{
		s = s.replace("$AGENT_RULES_PATH", rulesRepo).replace("%AGENT_RULES_PATH%", rulesRepo);
	}
	if (home.length)
	{
		s = s.replace("%USERPROFILE%", home).replace("$USERPROFILE", home).replace("$HOME", home);
		if (s == "~")
			s = home;
		else if (s.startsWith("~/") || s.startsWith("~\\"))
			s = buildPath(home, s[2 .. $]);
	}
	if (localApp.length)
		s = s.replace("%LOCALAPPDATA%", localApp).replace("$LOCALAPPDATA", localApp);
	if (appData.length)
		s = s.replace("%APPDATA%", appData).replace("$APPDATA", appData);

	return s;
}
