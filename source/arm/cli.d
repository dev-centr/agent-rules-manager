/// The `agent-rules` CLI for people and coding agents.
module arm.cli;

import std.algorithm.searching : canFind, startsWith;
import std.conv : to;
import std.file : exists, isFile, readText, thisExePath;
import std.json;
import std.stdio : stderr, write, writeln;
import std.string : indexOf, leftJustify, strip, toLower;

import arm.bootstrap : bootstrapResultToJson, buildInstallPrompt, generateBootstrapDoc;
import arm.bundle : buildRuleBundle, readLogicalRef;
import arm.client;
import arm.compose : composeOnce;
import arm.config : defaultConfig, detectHostname, loadOrDefaultConfig, resolveProfileId, RulesConfig, saveConfig;
import arm.engine.daemon : runEngine;
import arm.harnesses : harnessesToJson, harnessToJson, loadHarnesses;
import arm.layers : layersToJson, readLayerFile, resolveRuleLayers;
import arm.machine : GithubAccessRecord, sanitizeMachineMd, sanitizeResultToJson, upsertGithubAccessRow;
import arm.mcp : runMcp;
import arm.model : getBool, getLong, getStr;
import arm.mount : inspectMountStatus, mountResultToJson, mountWorkspace, unmountWorkspace;
import arm.repos : discoverRulesRepos, inspectRepo, reposToJson, RepoStatus;
import arm.rules_merge : applyHarnessRules, applyToJson, diffHarnessRules, diffToJson, inspectHarnessRules, inspectToJson;
import arm.skills : auditMatrixToJson, auditSkillMatrix, loadSkillCatalog, skillCatalogToJson;
import arm.workspace : inspectWorkspace, workspaceToJson;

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
	"no-color", "direct", "copy", "local-exclude", "include-skills",
	"sync-stubs", "bootstrap-only"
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

private ArmClient tryConnectClient(bool forceDirect)
{
	if (forceDirect)
		return null;
	auto c = new ArmClient();
	if (c.tryConnect(350))
		return c;
	return null;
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
	auto cfg = loadOrDefaultConfig(a.opt("config"), a.opt("code-root"));

	switch (cmd)
	{
	case "version":
		if (asJson)
			writeln(JSONValue(["name": JSONValue("agent-rules"), "version": JSONValue(armVersion)]).toString());
		else
			writeln("agent-rules ", armVersion);
		return 0;

	case "bootstrap":
		auto r = generateBootstrapDoc(cfg, a.opt("out"), !a.flag("bootstrap-only"), a.flag("sync-stubs"));
		if (asJson)
			writeln(bootstrapResultToJson(r).toPrettyString());
		else
		{
			writeln("Generated ", r.outputPath, " (", r.byteCount, " bytes)");
			writeln("  canonical: ", r.canonicalRepo);
			writeln("  personal:  ", r.personalRepo.length ? r.personalRepo : "(none)");
			writeln("  org repos: ", r.orgRepos.length);
			foreach (item; r.initializedFiles)
				writeln("  [", item.action, "] ", item.role, ": ", item.path);
		}
		return 0;

	case "install-prompt":
		auto fmt = a.opt("format", asJson ? "json" : "markdown").toLower;
		auto prompt = buildInstallPrompt(cfg, a.opt("workspace"));
		if (fmt == "json" || asJson)
		{
			writeln(JSONValue([
				"codeRoot": JSONValue(cfg.codeRoot),
				"workspace": JSONValue(a.opt("workspace")),
				"prompt": JSONValue(prompt),
			]).toPrettyString());
		}
		else
		{
			writeln(prompt);
		}
		return 0;

	case "mount":
		auto ws = a.opt("workspace", a.positional.length ? a.positional[0] : ".");
		auto mr = mountWorkspace(cfg, ws, a.opt("org"), a.flag("copy"), a.flag("local-exclude"));
		if (asJson)
			writeln(mountResultToJson(mr).toPrettyString());
		else
		{
			writeln("Mounted .agent-rules into ", mr.workspace, " (mode=", mr.mode, ", gitignore=", mr.gitignoreAction, ", ignoredByGit=", mr.ignoredByGit, ")");
			foreach (e; mr.entries)
				writeln("  ", leftJustify(e.slot, 12), " ", e.ok ? "[ok]" : "[err]", " ", e.mode, " -> ", e.targetPath);
			foreach (er; mr.errors)
				stderr.writeln("mount error: ", er);
		}
		return mr.ok ? 0 : 1;

	case "unmount":
		auto ws = a.opt("workspace", a.positional.length ? a.positional[0] : ".");
		auto ur = unmountWorkspace(ws);
		if (asJson)
			writeln(mountResultToJson(ur).toPrettyString());
		else
		{
			writeln("Unmounted ", ur.mountDir, " (gitignore=", ur.gitignoreAction, ")");
			foreach (er; ur.errors)
				stderr.writeln("unmount error: ", er);
		}
		return ur.ok ? 0 : 1;

	case "mount-status":
		auto ws = a.opt("workspace", a.positional.length ? a.positional[0] : ".");
		auto st = inspectMountStatus(ws);
		if (asJson)
			writeln(mountResultToJson(st).toPrettyString());
		else
		{
			writeln("Mount status for ", st.workspace, ": mounted=", st.mounted,
				st.mounted ? (" mode=" ~ st.mode ~ " ignoredByGit=" ~ st.ignoredByGit.to!string) : "");
			foreach (e; st.entries)
				writeln("  ", leftJustify(e.slot, 12), " ", e.ok ? "[present]" : "[missing]", " ", e.mode, " -> ", e.targetPath);
		}
		return 0;

	case "bundle":
		auto ws = a.opt("workspace", a.opt("repo"));
		auto b = buildRuleBundle(cfg, ws, a.opt("org"), a.flag("include-skills"));
		if (asJson)
			writeln(b.toPrettyString());
		else
		{
			writeln("# Aggregated Agent Rules Bundle (codeRoot=", cfg.codeRoot, ")");
			foreach (l; b["layers"].array)
			{
				if (!getBool(l, "present"))
					continue;
				writeln("\n## ", getStr(l, "title"), " (`", getStr(l, "path"), "`)");
				writeln(getStr(l, "content"));
			}
		}
		return 0;

	case "read":
		if (!a.positional.length && !a.opt("ref").length)
			throw new UsageException("usage: agent-rules read <ref> [--workspace PATH] [-json]");
		auto logicalRef = a.opt("ref", a.positional.length ? a.positional[0] : "");
		auto res = readLogicalRef(cfg, logicalRef, a.opt("workspace"));
		if (asJson)
			writeln(res.toPrettyString());
		else if (getBool(res, "ok"))
			write(getStr(res, "content"));
		else
			stderr.writeln("read error: ", getStr(res, "error"));
		return getBool(res, "ok") ? 0 : 1;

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
		auto directC = tryConnectClient(a.flag("direct"));
		if (directC !is null)
		{
			scope (exit)
				directC.close();
			auto res = directC.status(a.flag("fetch"), a.opt("repo"));
			if (asJson)
				writeln(res.toPrettyString());
			else
				printStatusSummary(res);
			return 0;
		}
		if (a.flag("fetch"))
		{
			auto c = ArmClient.connectOrStart(thisExePath());
			scope (exit)
				c.close();
			auto res = c.status(true, a.opt("repo"));
			if (asJson)
				writeln(res.toPrettyString());
			else
				printStatusSummary(res);
			return 0;
		}
		auto directSnap = directStatusJson(cfg, a.opt("repo"));
		if (asJson)
			writeln(directSnap.toPrettyString());
		else
			printStatusSummary(directSnap);
		return 0;

	case "repos":
		auto sub = a.positional.length ? a.positional[0].toLower : "list";
		if (sub == "list")
		{
			auto c = tryConnectClient(a.flag("direct") || !a.flag("fetch"));
			if (c !is null && !a.flag("direct"))
			{
				scope (exit)
					c.close();
				auto res = c.call("repos.list", JSONValue(["refresh": JSONValue(a.flag("fetch"))]));
				if (asJson)
					writeln(res.toPrettyString());
				else
					printRepos(res["repos"]);
				return 0;
			}
			RepoStatus[] list;
			foreach (d; discoverRulesRepos(cfg))
				list ~= inspectRepo(d.path, d.role, false);
			auto res = JSONValue(["repos": reposToJson(list)]);
			if (asJson)
				writeln(res.toPrettyString());
			else
				printRepos(res["repos"]);
			return 0;
		}
		auto c = ArmClient.connectOrStart(thisExePath());
		scope (exit)
			c.close();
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
		// Daemon-free rule inspection, non-destructive diff, and guarded apply
		if (sub == "inspect")
		{
			if (a.positional.length < 2)
				throw new UsageException("usage: agent-rules harnesses inspect <name> [-json]");
			auto insp = inspectHarnessRules(cfg, a.positional[1]);
			auto j = inspectToJson(insp);
			if (asJson)
				writeln(j.toPrettyString());
			else
			{
				writeln("Harness: ", insp.harness, " (", insp.detectedConvention, ")");
				writeln("  target: ", insp.targetPath);
				writeln("  exists=", insp.existsOnDisk, " readable=", insp.readable, " writable=", insp.writable);
				writeln("  managedBlock=", insp.hasManagedBlock, " userCustomizations=", insp.hasUserCustomizations);
				foreach (w; insp.warnings)
					writeln("  warning: ", w);
				if (insp.error.length)
					stderr.writeln("  error: ", insp.error);
			}
			return insp.error.length ? 1 : 0;
		}
		if (sub == "diff")
		{
			if (a.positional.length < 2)
				throw new UsageException("usage: agent-rules harnesses diff <name> [--mode managed-block|append|replace] [-json]");
			auto d = diffHarnessRules(cfg, a.positional[1], a.opt("mode", "managed-block"));
			if (asJson)
				writeln(diffToJson(d).toPrettyString());
			else
			{
				if (d.inspect.error.length)
				{
					stderr.writeln(d.inspect.error);
					return 1;
				}
				writeln("Target: ", d.inspect.targetPath, " (writable=", d.inspect.writable, ", changed=", d.changed, ")");
				if (d.changed)
					write(d.unifiedDiff);
				else
					writeln("Already up to date.");
			}
			return 0;
		}
		if (sub == "apply")
		{
			if (a.positional.length < 2)
				throw new UsageException("usage: agent-rules harnesses apply <name> [--mode managed-block|append|replace] [--content-file PATH] [--yes] [-json]");
			string customBody;
			auto cf = a.opt("content-file");
			if (cf.length)
			{
				if (!exists(cf) || !isFile(cf))
					throw new UsageException("content-file does not exist: " ~ cf);
				customBody = readText(cf);
			}
			auto ap = applyHarnessRules(cfg, a.positional[1], a.opt("mode", "managed-block"), customBody, a.flag("yes"));
			if (asJson)
				writeln(applyToJson(ap).toPrettyString());
			else
			{
				writeln(ap.message);
				if (ap.backupPath.length)
					writeln("  backup: ", ap.backupPath);
				if (ap.dryRun && ap.unifiedDiff.length)
					write(ap.unifiedDiff);
			}
			if (ap.dryRun)
				return 0;
			return ap.ok ? 0 : 1;
		}

		// Read-only list/show with daemon-free fallback
		auto hc = tryConnectClient(a.flag("direct"));
		if (sub == "show" || (sub == "audit" && a.positional.length > 1))
		{
			auto target = a.positional.length > 1 ? a.positional[1] : "";
			if (!target.length)
				throw new UsageException("usage: agent-rules harnesses show <name>");
			JSONValue res;
			if (hc !is null)
			{
				scope (exit)
					hc.close();
				res = hc.call("harnesses.show", JSONValue(["name": JSONValue(target)]));
			}
			else
			{
				res = directHarnessShowJson(cfg, target);
			}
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
		JSONValue listRes;
		if (hc !is null)
		{
			scope (exit)
				hc.close();
			listRes = hc.call("harnesses.list", JSONValue(["refresh": JSONValue(false)]));
		}
		else
		{
			listRes = JSONValue(["harnesses": harnessesToJson(loadHarnesses(cfg.harnessMdPath, cfg.codeRoot, cfg.rulesRepoPath))]);
		}
		if (asJson)
			writeln(listRes.toPrettyString());
		else
			printHarnesses(listRes["harnesses"]);
		return 0;

	case "skills":
		auto sub = a.positional.length ? a.positional[0].toLower : "matrix";
		auto sc = tryConnectClient(a.flag("direct"));
		JSONValue res;
		if (sc !is null)
		{
			scope (exit)
				sc.close();
			res = sc.call("skills.matrix", JSONValue(["refresh": JSONValue(false)]));
		}
		else
		{
			auto hs = loadHarnesses(cfg.harnessMdPath, cfg.codeRoot, cfg.rulesRepoPath);
			auto cats = loadSkillCatalog(cfg.codeRoot, cfg.rulesRepoPath);
			res = JSONValue([
				"skills": skillCatalogToJson(cats),
				"harnesses": harnessesToJson(hs),
				"matrix": auditMatrixToJson(auditSkillMatrix(cats, hs)),
			]);
		}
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
		auto lc = tryConnectClient(a.flag("direct"));
		JSONValue res;
		if (lc !is null)
		{
			scope (exit)
				lc.close();
			JSONValue p = JSONValue([
				"repo": JSONValue(a.opt("repo")),
				"read": JSONValue(a.opt("read")),
			]);
			res = lc.call("layers.list", p);
		}
		else
		{
			auto ls = resolveRuleLayers(cfg.codeRoot, a.opt("repo"), cfg.rulesRepoPath);
			res = JSONValue(["layers": layersToJson(ls)]);
			auto rid = a.opt("read");
			if (rid.length)
			{
				foreach (l; ls)
					if (l.id == rid)
					{
						res["content"] = JSONValue(l.present ? readLayerFile(l.path) : "");
						break;
					}
			}
		}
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
		if (sub == "clean")
		{
			auto c = ArmClient.connectOrStart(thisExePath());
			scope (exit)
				c.close();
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
		auto wc = tryConnectClient(a.flag("direct"));
		JSONValue res;
		if (wc !is null)
		{
			scope (exit)
				wc.close();
			res = wc.call("workspace.status", JSONValue(["refresh": JSONValue(false)]));
		}
		else
		{
			res = workspaceToJson(inspectWorkspace(cfg.agentWorkspaceRoot));
		}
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
		auto cc = tryConnectClient(a.flag("direct"));
		JSONValue res;
		if (cc !is null)
		{
			scope (exit)
				cc.close();
			res = cc.call("compose.run");
		}
		else
		{
			import arm.compose : composeResultToJson;
			res = composeResultToJson(composeOnce(cfg, detectHostname()));
		}
		if (asJson)
			writeln(res.toPrettyString());
		else
			writeln("Composed ", getStr(res, "composedPath"), " (profile=", getStr(res, "profile"), ")");
		return 0;

	case "machine":
		import std.path : buildPath;
		auto sub = a.positional.length ? a.positional[0].toLower : "sanitize";
		auto machinePath = buildPath(cfg.codeRoot, "machine.md");
		if (sub == "sanitize")
		{
			auto r = sanitizeMachineMd(machinePath, a.flag("dry-run"));
			if (asJson)
				writeln(sanitizeResultToJson(r).toPrettyString());
			else
				writeln("machine.md sanitize (changed=", r.changed, ", dryRun=", a.flag("dry-run"),
					", dupBlocks=", r.duplicateBlocksRemoved, ", dupRows=", r.duplicateRowsRemoved,
					", mojibakeFixed=", r.mojibakeFixed, ", uniqueRepos=", r.uniqueRepoCount, "): ", r.path);
			return 0;
		}
		if (sub == "record-access")
		{
			auto repoName = a.opt("repo");
			if (!repoName.length)
				throw new UsageException("usage: agent-rules machine record-access --repo OWNER/REPO --perm PERM --fork BOOL --default BRANCH --protected VALUE --route ROUTE [--identity LOGIN] [--checked ISO]");
			GithubAccessRecord rec;
			rec.repo = repoName;
			rec.perm = a.opt("perm", "READ");
			rec.fork = a.opt("fork", "false");
			rec.defaultBranch = a.opt("default", "main");
			rec.protected_ = a.opt("protected", "false");
			rec.route = a.opt("route", "blocked");
			rec.checked = a.opt("checked");
			auto r = upsertGithubAccessRow(machinePath, rec, a.opt("identity"), a.opt("checked"));
			if (asJson)
				writeln(sanitizeResultToJson(r).toPrettyString());
			else
				writeln("Recorded ", rec.repo, " -> ", rec.route, " in ", r.path, " (uniqueRepos=", r.uniqueRepoCount, ")");
			return 0;
		}
		throw new UsageException("usage: agent-rules machine <sanitize|record-access>");

	default:
		throw new UsageException("unknown command '" ~ args[1] ~ "'. Run `agent-rules help`.");
	}
}

private JSONValue directStatusJson(const RulesConfig cfg, string projectRepo)
{
	RepoStatus[] repos;
	foreach (d; discoverRulesRepos(cfg))
		repos ~= inspectRepo(d.path, d.role, false);
	auto hs = loadHarnesses(cfg.harnessMdPath, cfg.codeRoot, cfg.rulesRepoPath);
	auto cats = loadSkillCatalog(cfg.codeRoot, cfg.rulesRepoPath);
	auto mat = auditSkillMatrix(cats, hs);
	auto ls = resolveRuleLayers(cfg.codeRoot, projectRepo, cfg.rulesRepoPath);
	auto ws = inspectWorkspace(cfg.agentWorkspaceRoot);
	return JSONValue([
		"direct": JSONValue(true),
		"hostname": JSONValue(detectHostname()),
		"repos": reposToJson(repos),
		"harnesses": harnessesToJson(hs),
		"skills": skillCatalogToJson(cats),
		"matrix": auditMatrixToJson(mat),
		"layers": layersToJson(ls),
		"workspace": workspaceToJson(ws),
	]);
}

private JSONValue directHarnessShowJson(const RulesConfig cfg, string name)
{
	auto hs = loadHarnesses(cfg.harnessMdPath, cfg.codeRoot, cfg.rulesRepoPath);
	foreach (h; hs)
	{
		if (h.name.toLower == name.toLower)
			return harnessToJson(h);
	}
	throw new ArmError(-32004, "unknown harness: " ~ name);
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
