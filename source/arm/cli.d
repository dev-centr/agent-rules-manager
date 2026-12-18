/// The `agent-rules` CLI for people and coding agents.
module arm.cli;

import std.algorithm.searching : canFind, startsWith;
import std.conv : to;
import std.file : exists, thisExePath;
import std.json;
import std.stdio : stderr, write, writeln;
import std.string : indexOf, leftJustify, strip, toLower;

import arm.client;
import arm.compose : composeOnce;
import arm.config : defaultConfig, detectHostname, loadOrDefaultConfig, resolveProfileId, saveConfig;
import arm.engine.daemon : runEngine;
import arm.mcp : runMcp;
import arm.model : getBool, getLong, getStr;

class UsageException : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
	}
}

struct Args
{
	string[string] opts;
	bool[string] flags;
	string[] positional;

	string opt(string name, string def = "") const
	{
		if (auto p = name in opts)
			return *p;
		return def;
	}

	bool flag(string name) const
	{
		return (name in flags) !is null;
	}
}

private immutable string[] boolFlags = [
	"json", "fetch", "push", "dry-run", "yes", "force", "all", "allow-override",
	"listen", "serve", "compose", "write-config", "debug-dump", "version", "V",
	"no-color"
];

Args parseArgs(string[] args)
{
	Args a;
	for (size_t i = 0; i < args.length; i++)
	{
		auto s = args[i];
		if (s.length > 1 && s[0] == '-' && !(s[1] >= '0' && s[1] <= '9'))
		{
			auto name = s[1] == '-' ? s[2 .. $] : s[1 .. $];
			string value;
			bool hasValue;
			auto eq = name.indexOf('=');
			if (eq > 0)
			{
				value = name[eq + 1 .. $];
				name = name[0 .. eq];
				hasValue = true;
			}
			if (hasValue)
			{
				a.opts[name] = value;
			}
			else if (boolFlags.canFind(name))
			{
				a.flags[name] = true;
			}
			else if (i + 1 < args.length)
			{
				a.opts[name] = args[++i];
			}
			else
			{
				a.flags[name] = true;
			}
		}
		else
		{
			a.positional ~= s;
		}
	}
	return a;
}

int run(string[] args)
{
	if (args.length < 2)
		return 0;

	// Legacy rulesd flag compatibility (--serve, --compose, --write-config, --debug-dump, --version)
	if (args[1].startsWith("-"))
	{
		auto a = parseArgs(args[1 .. $]);
		return runLegacyFlags(a);
	}

	auto cmd = args[1].toLower;
	auto a = parseArgs(args[2 .. $]);
	bool asJson = a.flag("json");

	switch (cmd)
	{
	case "version":
		if (asJson)
			writeln(JSONValue(["name": JSONValue("agent-rules"), "version": JSONValue(armVersion)]).toString());
		else
			writeln("agent-rules ", armVersion);
		return 0;

	case "mcp":
		return runMcp();

	case "engine":
		auto sub = a.positional.length ? a.positional[0].toLower : "status";
		if (sub == "run")
			return runEngine(a.opt("config"), a.opt("code-root"));
		if (sub == "status")
		{
			auto c = new ArmClient();
			if (!c.tryConnect())
			{
				if (asJson)
					writeln(`{"running":false}`);
				else
					writeln("Engine is stopped.");
				return 0;
			}
			scope (exit)
				c.close();
			auto info = c.call("engine.info");
			if (asJson)
				writeln(info.toPrettyString());
			else
			{
				writeln("Engine running: pid=", getLong(info, "pid"),
					" version=", getStr(info, "version"),
					" http=127.0.0.1:", getLong(info, "httpPort"),
					" pipe=", getStr(info, "pipe"));
			}
			return 0;
		}
		if (sub == "stop")
		{
			auto c = new ArmClient();
			if (!c.tryConnect())
			{
				if (asJson)
					writeln(`{"stopping":false,"running":false}`);
				else
					writeln("Engine is not running.");
				return 0;
			}
			scope (exit)
				c.close();
			auto res = c.call("engine.shutdown");
			if (asJson)
				writeln(res.toString());
			else
				writeln("Engine stopping.");
			return 0;
		}
		throw new UsageException("usage: agent-rules engine <run|status|stop>");

	case "serve":
		auto sub = a.positional.length ? a.positional[0].toLower : "";
		if (sub == "status")
			return run([args[0], "engine", "status"] ~ args[3 .. $]);
		if (sub == "stop")
			return run([args[0], "engine", "stop"] ~ args[3 .. $]);
		if (a.flag("listen"))
			return runEngine(a.opt("config"), a.opt("code-root"));
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		auto info = c.call("engine.info");
		if (asJson)
			writeln(info.toPrettyString());
		else
			writeln("Started Agent Rules Manager engine: pid=", getLong(info, "pid"),
				" url=http://127.0.0.1:", getLong(info, "httpPort"),
				" stop=`agent-rules engine stop`");
		return 0;

	case "status":
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		auto res = c.status(a.flag("fetch"), a.opt("repo"));
		if (asJson)
			writeln(res.toPrettyString());
		else
			printStatusSummary(res);
		return 0;

	case "repos":
		auto sub = a.positional.length ? a.positional[0].toLower : "list";
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		if (sub == "list")
		{
			auto res = c.call("repos.list", JSONValue(["refresh": JSONValue(a.flag("fetch"))]));
			if (asJson)
				writeln(res.toPrettyString());
			else
				printRepos(res["repos"]);
			return 0;
		}
		if (sub == "fetch")
		{
			JSONValue p = JSONValue.emptyObject;
			if (a.positional.length > 1)
				p["repo"] = a.positional[1];
			auto res = c.call("repos.fetch", p);
			if (asJson)
				writeln(res.toPrettyString());
			else
				printRepos(res["repos"]);
			return 0;
		}
		if (sub == "guard")
		{
			if (a.positional.length < 2)
				throw new UsageException("usage: agent-rules repos guard <repo>");
			auto res = c.call("repos.guard", JSONValue(["repo": JSONValue(a.positional[1])]));
			if (asJson)
				writeln(res.toPrettyString());
			else
				printGuard(res);
			return getStr(res, "status") == "blocked" ? 4 : 0;
		}
		if (sub == "pull")
		{
			if (a.positional.length < 2)
				throw new UsageException("usage: agent-rules repos pull <repo> [--allow-override]");
			JSONValue p = JSONValue([
				"repo": JSONValue(a.positional[1]),
				"allowOverride": JSONValue(a.flag("allow-override")),
			]);
			auto res = c.call("repos.pull", p);
			if (asJson)
				writeln(res.toPrettyString());
			else
				writeln(getStr(res, "message"));
			if (getBool(res, "blocked"))
				return 4;
			return getBool(res, "ok") ? 0 : 1;
		}
		if (sub == "push")
		{
			if (a.positional.length < 2)
				throw new UsageException("usage: agent-rules repos push <repo>");
			auto res = c.call("repos.push", JSONValue(["repo": JSONValue(a.positional[1])]));
			if (asJson)
				writeln(res.toPrettyString());
			else
				writeln(getBool(res, "ok") ? "Pushed." : ("Push failed: " ~ getStr(res["repo"], "lastError")));
			return getBool(res, "ok") ? 0 : 1;
		}
		throw new UsageException("usage: agent-rules repos <list|fetch|guard|pull|push>");

	case "harnesses":
		auto sub = a.positional.length ? a.positional[0].toLower : "list";
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		if (sub == "show" || (sub == "audit" && a.positional.length > 1))
		{
			auto target = a.positional.length > 1 ? a.positional[1] : "";
			if (!target.length)
				throw new UsageException("usage: agent-rules harnesses show <name>");
			auto res = c.call("harnesses.show", JSONValue(["name": JSONValue(target)]));
			if (asJson)
				writeln(res.toPrettyString());
			else
			{
				writeln(getStr(res, "name"), " [", getStr(res, "driftState"), "]");
				writeln("  synced: ", getStr(res, "syncedLabel"), " (", getStr(res, "syncedSha"), ")");
				writeln("  always-on: ", getStr(res, "alwaysOnRulesPath"));
				writeln("  local-rules: ", getStr(res, "localRulesDir"));
				writeln("  skills-root: ", getStr(res, "skillsDiscoveryRoot"));
			}
			return 0;
		}
		auto res = c.call("harnesses.list", JSONValue(["refresh": JSONValue(false)]));
		if (asJson)
			writeln(res.toPrettyString());
		else
			printHarnesses(res["harnesses"]);
		return 0;

	case "skills":
		auto sub = a.positional.length ? a.positional[0].toLower : "matrix";
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		auto res = c.call("skills.matrix", JSONValue(["refresh": JSONValue(false)]));
		if (sub == "show")
		{
			if (a.positional.length < 2)
				throw new UsageException("usage: agent-rules skills show <name>");
			auto want = a.positional[1].toLower;
			foreach (s; res["skills"].array)
			{
				if (getStr(s, "name").toLower == want)
				{
					if (asJson)
						writeln(s.toPrettyString());
					else
					{
						writeln(getStr(s, "name"), " (", getStr(s, "source"), ", ", getStr(s, "catalogStatus"), ")");
						writeln("  path: ", getStr(s, "skillMdPath"));
						writeln("  triggers: ", getStr(s, "triggers"));
						writeln("  description: ", getStr(s, "description"));
					}
					return 0;
				}
			}
			throw new ArmError(-32004, "unknown skill: " ~ a.positional[1]);
		}
		if (asJson)
			writeln(res.toPrettyString());
		else
		{
			writeln("Catalog skills: ", res["skills"].array.length);
			foreach (s; res["skills"].array)
				writeln("  ", leftJustify(getStr(s, "name"), 28), " ", leftJustify(getStr(s, "source"), 10), " ", getStr(s, "catalogStatus"));
		}
		return 0;

	case "sync":
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		auto hName = a.opt("harness");
		bool allH = a.flag("all") || !hName.length;
		JSONValue p = JSONValue([
			"harness": JSONValue(hName),
			"all": JSONValue(allH),
			"fetch": JSONValue(a.flag("fetch")),
			"push": JSONValue(a.flag("push")),
			"dryRun": JSONValue(a.flag("dry-run")),
			"force": JSONValue(a.flag("force")),
		]);
		auto res = c.call("harnesses.sync", p);
		if (asJson)
			writeln(res.toPrettyString());
		else
		{
			foreach (r; res["results"].array)
			{
				writeln(getStr(r, "harness"), ": ok=", getBool(r, "ok"),
					" linked=", r["linked"].array.length,
					" repaired=", r["repaired"].array.length,
					" sha=", getStr(r, "stampedSha"));
			}
		}
		return 0;

	case "layers":
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		JSONValue p = JSONValue([
			"repo": JSONValue(a.opt("repo")),
			"read": JSONValue(a.opt("read")),
		]);
		auto res = c.call("layers.list", p);
		if (asJson)
			writeln(res.toPrettyString());
		else
		{
			foreach (l; res["layers"].array)
				writeln("  ", leftJustify(getStr(l, "title"), 12), " ", getBool(l, "present") ? "[present]" : "[absent] ", " ", getStr(l, "path"));
			if (auto content = "content" in res.object)
				if (content.str.length)
					writeln("\n---\n", content.str);
		}
		return 0;

	case "workspace":
		auto sub = a.positional.length ? a.positional[0].toLower : "status";
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		if (sub == "clean")
		{
			if (!a.flag("dry-run") && !a.flag("yes"))
				throw new UsageException("Pass --dry-run to preview or --yes to delete aged scratch.");
			auto days = a.opt("older-than", "14").to!int;
			auto res = c.call("workspace.cleanScratch", JSONValue([
				"olderThanDays": JSONValue(days),
				"dryRun": JSONValue(a.flag("dry-run")),
			]));
			if (asJson)
				writeln(res.toPrettyString());
			else
				writeln("Scratch clean (dryRun=", getBool(res, "dryRun"), "): removed=", res["removed"].array.length, " freedBytes=", getLong(res, "freedBytes"));
			return 0;
		}
		auto res = c.call("workspace.status", JSONValue(["refresh": JSONValue(false)]));
		if (asJson)
			writeln(res.toPrettyString());
		else
		{
			writeln("AgentWorkspace: ", getStr(res, "rootPath"), " (linkHealthy=", getBool(res, "linkHealthy"), ")");
			writeln("  utilities: ", res["utilities"].array.length);
			writeln("  scratch buckets: ", res["scratchBuckets"].array.length, " (", getLong(res, "totalScratchBytes"), " bytes)");
			writeln("  sessions: ", getLong(res, "totalSessionCount"));
			writeln("  spill roots (read-only): ", res["spillRoots"].array.length);
		}
		return 0;

	case "compose":
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
		auto res = c.call("compose.run");
		if (asJson)
			writeln(res.toPrettyString());
		else
			writeln("Composed ", getStr(res, "composedPath"), " (profile=", getStr(res, "profile"), ")");
		return 0;

	default:
		throw new UsageException("unknown command '" ~ args[1] ~ "'. Run `agent-rules help`.");
	}
}

private int runLegacyFlags(const Args a)
{
	if (a.flag("version") || a.flag("V"))
	{
		writeln("agent-rules ", armVersion);
		return 0;
	}
	auto codeRoot = a.opt("code-root");
	auto configPath = a.opt("config");
	if (a.flag("write-config"))
	{
		auto cfg = loadOrDefaultConfig(configPath, codeRoot);
		saveConfig(cfg.configPath, cfg);
		writeln("wrote config to ", cfg.configPath);
		return 0;
	}
	auto cfg = loadOrDefaultConfig(configPath, codeRoot);
	auto hostname = detectHostname();
	if (a.flag("debug-dump"))
	{
		auto dump = JSONValue([
			"version": JSONValue(armVersion),
			"hostname": JSONValue(hostname),
			"profile": JSONValue(resolveProfileId(cfg, hostname)),
			"code_root": JSONValue(cfg.codeRoot),
			"rules_repo_path": JSONValue(cfg.rulesRepoPath),
			"composed_path": JSONValue(cfg.composedPath),
			"ipc_port": JSONValue(cfg.ipcPort),
		]);
		writeln(dump.toPrettyString());
		return 0;
	}
	if (a.flag("compose") && !a.flag("serve"))
	{
		auto r = composeOnce(cfg, hostname);
		writeln("composed ", r.composedPath, " profile=", r.profileId);
		return 0;
	}
	return runEngine(configPath, codeRoot);
}

private void printStatusSummary(const JSONValue res)
{
	writeln("Agent Rules Manager ", armVersion, " (host=", getStr(res, "hostname"), ")");
	writeln("\nRepositories:");
	printRepos(res["repos"]);
	writeln("\nHarnesses:");
	printHarnesses(res["harnesses"]);
	writeln("\nWorkspace: ", getStr(res["workspace"], "rootPath"),
		" | scratch=", getLong(res["workspace"], "totalScratchBytes"), " B",
		" | sessions=", getLong(res["workspace"], "totalSessionCount"));
}

private void printRepos(const JSONValue repos)
{
	foreach (r; repos.array)
	{
		writeln("  ", leftJustify(getStr(r, "name"), 34), " ",
			leftJustify(getStr(r, "state"), 10), " ",
			leftJustify(getStr(r, "head"), 9), " ",
			"ahead=", getLong(r, "ahead"), " behind=", getLong(r, "behind"),
			" ", getStr(r, "nearestTag"));
	}
}

private void printHarnesses(const JSONValue hs)
{
	foreach (h; hs.array)
	{
		writeln("  ", leftJustify(getStr(h, "name"), 16), " ",
			leftJustify(getStr(h, "driftState"), 14), " ",
			leftJustify(getStr(h, "syncedLabel"), 22), " ",
			getStr(h, "skillsDiscoveryRoot"));
	}
}

private void printGuard(const JSONValue g)
{
	writeln("Guard status: ", getStr(g, "status"), " (incoming=", getLong(g, "incomingCount"), ", guardPresenceOk=", getBool(g, "guardPresenceOk"), ")");
	foreach (f; g["findings"].array)
		writeln("  [", getStr(f, "severity"), "] ", getStr(f, "category"), " ", getStr(f, "file"), ":", getLong(f, "line"), " - ", getStr(f, "reason"));
}
