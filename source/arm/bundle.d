/// Daemon-free rule aggregator (`bundle`, `read`), UTCP discovery manifest, and Stateless Streamable HTTP MCP.
module arm.bundle;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.array : replace, split;
import std.conv : to;
import std.file : exists, isFile, readText;
import std.json;
import std.path : buildNormalizedPath, buildPath, dirName, relativePath;
import std.process : environment;
import std.string : strip, toLower;

import arm.bootstrap : buildInstallPrompt, generateBootstrapDoc;
import arm.config : RulesConfig;
import arm.layers : resolveRuleLayers, RuleLayer;
import arm.model : getBool, getStr, isoNow, normSlashes;
import arm.mount : inspectMountStatus, mountResultToJson;
import arm.repos : discoverRulesRepos, inspectRepo;
import arm.rules_merge : diffHarnessRules, diffToJson, inspectHarnessRules, inspectToJson, sha256Hex;
import arm.skills : findPersonalRepoPath, loadSkillCatalog;

/// Aggregate all effective layered rules, provenance metadata, and optional active skill summaries.
JSONValue buildRuleBundle(const RulesConfig cfg, string workspace = "", string orgOverride = "", bool includeSkills = false)
{
	auto codeCanon = cfg.codeRoot.length ? buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules") : "";
	auto canonRoot = (codeCanon.length && exists(codeCanon)) ? codeCanon : cfg.rulesRepoPath;
	auto layers = resolveRuleLayers(cfg.codeRoot, workspace, canonRoot);
	auto discovered = discoverRulesRepos(cfg);

	JSONValue[] repoProvs;
	foreach (d; discovered)
	{
		auto st = inspectRepo(d.path, d.role, false);
		repoProvs ~= JSONValue([
			"name": JSONValue(st.name),
			"role": JSONValue(st.role),
			"path": JSONValue(st.path),
			"head": JSONValue(st.head),
			"nearestTag": JSONValue(st.nearestTag),
			"remoteTag": JSONValue(st.remoteTag),
			"dirty": JSONValue(st.dirty),
		]);
	}

	JSONValue[] layerPayloads;
	foreach (l; layers)
	{
		string resolvedPath = l.path;
		bool present = l.present;
		if (l.id == "org" && orgOverride.length)
		{
			auto ov = buildPath(cfg.codeRoot, "github.com", orgOverride, "agent-rules", "AGENTS.md");
			if (exists(ov) && isFile(ov))
			{
				resolvedPath = ov;
				present = true;
			}
		}
		string content;
		string digest;
		if (present && exists(resolvedPath) && isFile(resolvedPath))
		{
			content = safeReadBounded(resolvedPath, 256 * 1024);
			digest = sha256Hex(content);
		}
		JSONValue[] pageItems;
		foreach (p; l.pages)
		{
			auto pc = exists(p.path) && isFile(p.path) ? safeReadBounded(p.path, 64 * 1024) : "";
			pageItems ~= JSONValue([
				"label": JSONValue(p.label),
				"path": JSONValue(p.path),
				"bytes": JSONValue(cast(long) pc.length),
				"sha256": JSONValue(pc.length ? sha256Hex(pc) : ""),
				"content": JSONValue(pc),
			]);
		}
		layerPayloads ~= JSONValue([
			"id": JSONValue(l.id),
			"title": JSONValue(l.title),
			"place": JSONValue(l.place),
			"detail": JSONValue(l.detail),
			"path": JSONValue(resolvedPath),
			"present": JSONValue(present),
			"bytes": JSONValue(cast(long) content.length),
			"sha256": JSONValue(digest),
			"content": JSONValue(content),
			"pages": JSONValue(pageItems),
		]);
	}

	JSONValue[] skillItems;
	if (includeSkills)
	{
		size_t totalBytes = 0;
		enum maxTotal = 768 * 1024;
		foreach (s; loadSkillCatalog(cfg.codeRoot, canonRoot))
		{
			if (s.catalogStatus == "deprecated" || !s.hasSkillMd)
				continue;
			string bodyText;
			if (totalBytes < maxTotal)
			{
				bodyText = safeReadBounded(s.skillMdPath, 32 * 1024);
				totalBytes += bodyText.length;
			}
			skillItems ~= JSONValue([
				"name": JSONValue(s.name),
				"source": JSONValue(s.source),
				"triggers": JSONValue(s.triggers),
				"description": JSONValue(s.description),
				"path": JSONValue(s.skillMdPath),
				"content": JSONValue(bodyText),
			]);
		}
	}

	return JSONValue([
		"generatedAt": JSONValue(isoNow()),
		"codeRoot": JSONValue(cfg.codeRoot),
		"workspace": JSONValue(workspace),
		"orgOverride": JSONValue(orgOverride),
		"repos": JSONValue(repoProvs),
		"layers": JSONValue(layerPayloads),
		"skillsIncluded": JSONValue(includeSkills),
		"skills": JSONValue(skillItems),
		"installPrompt": JSONValue(buildInstallPrompt(cfg, workspace)),
	]);
}

/// Safely read a logical rule/skill reference (`canonical/...`, `personal/...`, `org:<owner>/...`, `skill:<name>`, `bootstrap`, `install-prompt`).
JSONValue readLogicalRef(const RulesConfig cfg, string logicalRef, string workspace = "")
{
	auto r = logicalRef.strip;
	if (!r.length || r.canFind('\0') || r.canFind(".."))
	{
		return JSONValue([
			"ok": JSONValue(false),
			"ref": JSONValue(logicalRef),
			"error": JSONValue("Invalid or unsafe rule reference."),
		]);
	}

	if (r == "install-prompt")
	{
		auto p = buildInstallPrompt(cfg, workspace);
		return JSONValue(["ok": JSONValue(true), "ref": JSONValue(r), "sha256": JSONValue(sha256Hex(p)), "content": JSONValue(p)]);
	}
	if (r == "bootstrap")
	{
		auto bp = buildPath(cfg.codeRoot, "AGENT-BOOTSTRAP.md");
		auto content = exists(bp) && isFile(bp) ? safeReadBounded(bp, 256 * 1024) : generateBootstrapDoc(cfg).content;
		return JSONValue(["ok": JSONValue(true), "ref": JSONValue(r), "path": JSONValue(bp), "sha256": JSONValue(sha256Hex(content)), "content": JSONValue(content)]);
	}
	if (r == "machine" || r == "machine.md")
		return readBoundFile(r, cfg.codeRoot, "machine.md");
	if (r == "harness" || r == "harness.md")
		return readBoundFile(r, dirName(cfg.harnessMdPath), baseNameOrDefault(cfg.harnessMdPath, "harness.md"));

	if (r.startsWith("canonical/"))
	{
		auto codeCanon = cfg.codeRoot.length ? buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules") : "";
		auto canonRoot = (codeCanon.length && exists(codeCanon)) ? codeCanon : cfg.rulesRepoPath;
		return readBoundFile(r, canonRoot, r[10 .. $]);
	}

	if (r.startsWith("personal/"))
	{
		auto codeCanon = cfg.codeRoot.length ? buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules") : "";
		auto canonRoot = (codeCanon.length && exists(codeCanon)) ? codeCanon : cfg.rulesRepoPath;
		auto pDir = findPersonalRepoPath(cfg.codeRoot, canonRoot);
		if (!pDir.length)
			return JSONValue(["ok": JSONValue(false), "ref": JSONValue(r), "error": JSONValue("No personal agent-rules repo found.")]);
		return readBoundFile(r, pDir, r[9 .. $]);
	}

	if (r.startsWith("org:"))
	{
		auto rest = r[4 .. $];
		auto slash = indexOfChar(rest, '/');
		auto owner = slash > 0 ? rest[0 .. slash] : rest;
		auto sub = slash > 0 ? rest[slash + 1 .. $] : "AGENTS.md";
		if (!owner.length || owner.canFind("\\") || owner.canFind(".."))
			return JSONValue(["ok": JSONValue(false), "ref": JSONValue(r), "error": JSONValue("Invalid org ref.")]);
		auto orgRoot = buildPath(cfg.codeRoot, "github.com", owner, "agent-rules");
		return readBoundFile(r, orgRoot, sub);
	}

	if (r.startsWith("skill:"))
	{
		auto codeCanon = cfg.codeRoot.length ? buildPath(cfg.codeRoot, "github.com", "dev-centr", "agent-rules") : "";
		auto canonRoot = (codeCanon.length && exists(codeCanon)) ? codeCanon : cfg.rulesRepoPath;
		auto name = r[6 .. $].strip;
		foreach (s; loadSkillCatalog(cfg.codeRoot, canonRoot))
		{
			if (s.name.toLower == name.toLower && s.hasSkillMd)
				return readBoundFile(r, s.sourceDir, "SKILL.md");
		}
		return JSONValue(["ok": JSONValue(false), "ref": JSONValue(r), "error": JSONValue("Unknown skill: " ~ name)]);
	}

	if (r.startsWith("project/") && workspace.length)
		return readBoundFile(r, workspace, r[8 .. $]);

	return JSONValue([
		"ok": JSONValue(false),
		"ref": JSONValue(r),
		"error": JSONValue("Unsupported ref scheme. Use bootstrap, install-prompt, canonical/<path>, personal/<path>, org:<owner>/<path>, or skill:<name>."),
	]);
}

/// Build the UTCP JSON discovery manifest for loopback HTTP callers (`GET /v1/utcp.json`).
JSONValue buildUtcpManual(ushort port)
{
	auto baseUrl = "http://127.0.0.1:" ~ port.to!string() ~ "/v1";
	JSONValue tool(string name, string desc, string method, string path, string[] requiredParams = null)
	{
		JSONValue props = JSONValue.emptyObject;
		if (path.canFind("{harness}"))
			props["harness"] = JSONValue(["type": "string", "description": "Harness identifier (antigravity, cursor, claude-code, codex, opencode)"]);
		if (path.canFind("bundle"))
		{
			props["workspace"] = JSONValue(["type": "string", "description": "Workspace repo path"]);
			props["org"] = JSONValue(["type": "string", "description": "Optional org owner override"]);
			props["includeSkills"] = JSONValue(["type": "boolean", "description": "Include active skill bodies"]);
		}
		if (path.canFind("read"))
			props["ref"] = JSONValue(["type": "string", "description": "Logical ref (e.g. canonical/user.md, personal/user.md, skill:sync-agent-rules)"]);
		JSONValue[] req;
		foreach (rq; requiredParams)
			req ~= JSONValue(rq);
		return JSONValue([
			"name": JSONValue(name),
			"description": JSONValue(desc),
			"tool_call_template": JSONValue([
				"call_template_type": JSONValue("http"),
				"http_method": JSONValue(method),
				"url": JSONValue(baseUrl ~ path),
			]),
			"inputs": JSONValue([
				"type": JSONValue("object"),
				"properties": props,
				"required": JSONValue(req),
			]),
		]);
	}

	return JSONValue([
		"utcp_version": JSONValue("1.0"),
		"manual_version": JSONValue("1.0.0"),
		"name": JSONValue("agent-rules-manager"),
		"description": JSONValue("Aggregated layered agent rules, bootstrap instructions, workspace mount status, and safe non-destructive harness rule inspection."),
		"tools": JSONValue([
			tool("get_install_prompt", "Return the universal seed prompt for bootstrapping any AI agent/harness.", "GET", "/install-prompt"),
			tool("get_bootstrap_doc", "Return generated AGENT-BOOTSTRAP.md metadata and contents.", "GET", "/bootstrap"),
			tool("get_rule_bundle", "Aggregate effective 9-layer policy files with SHAs and provenance.", "GET", "/bundle"),
			tool("read_rule_or_skill", "Read a single logical rule or skill file by ref.", "GET", "/read?ref={ref}", ["ref"]),
			tool("inspect_harness_rules", "Inspect current on-disk harness rules, permissions, and user customizations.", "GET", "/harnesses/{harness}/rules", ["harness"]),
			tool("diff_harness_rules", "Preview a non-destructive managed-block merge diff for a harness rule file.", "POST", "/harnesses/{harness}/rules/diff", ["harness"]),
			tool("get_mount_status", "Inspect `.agent-rules/` virtual mount status for a workspace.", "GET", "/mount/status"),
		]),
	]);
}

/// Stateless Streamable HTTP MCP handler (`2026-07-28`, strictly read-only aggregator & inspect/diff tools).
JSONValue handleStatelessMcpJsonRpc(const RulesConfig cfg, string rawBody)
{
	JSONValue req;
	try
		req = parseJSON(rawBody);
	catch (Exception e)
		return jsonRpcError(JSONValue(null), -32700, "Parse error: " ~ e.msg);

	if (req.type != JSONType.object)
		return jsonRpcError(JSONValue(null), -32600, "Invalid JSON-RPC request");

	JSONValue id = ("id" in req.object) !is null ? req["id"] : JSONValue(null);
	auto method = getStr(req, "method");
	JSONValue params = ("params" in req.object) !is null ? req["params"] : JSONValue.emptyObject;

	if (method == "notifications/initialized")
		return JSONValue.emptyObject;

	if (method == "initialize")
	{
		return jsonRpcResult(id, JSONValue([
			"protocolVersion": JSONValue("2026-07-28"),
			"capabilities": JSONValue([
				"tools": JSONValue.emptyObject,
			]),
			"serverInfo": JSONValue([
				"name": JSONValue("agent-rules-aggregator"),
				"version": JSONValue("1.0.0"),
			]),
			"instructions": JSONValue("Stateless read-only aggregator for layered agent-rules discovery, inspection, and non-destructive diffing. Write actions stay gated in CLI (--yes) or desktop UI."),
		]));
	}

	if (method == "ping")
		return jsonRpcResult(id, JSONValue.emptyObject);

	if (method == "tools/list")
	{
		return jsonRpcResult(id, JSONValue([
			"tools": JSONValue([
				mcpToolDef("get_install_prompt", "Return the universal seed prompt with 3 sandboxed workflows.", `{"type":"object","properties":{"workspace":{"type":"string"}}}`),
				mcpToolDef("get_rule_bundle", "Aggregate effective 9-layer rules and provenance JSON.", `{"type":"object","properties":{"workspace":{"type":"string"},"org":{"type":"string"},"includeSkills":{"type":"boolean"}}}`),
				mcpToolDef("read_rule_or_skill", "Read a single logical rule or skill file (`canonical/...`, `personal/...`, `org:<owner>/...`, `skill:<name>`, `bootstrap`).", `{"type":"object","properties":{"ref":{"type":"string"},"workspace":{"type":"string"}},"required":["ref"]}`),
				mcpToolDef("inspect_harness_rules", "Read current on-disk harness rule file, permissions, and managed-block status.", `{"type":"object","properties":{"harness":{"type":"string"}},"required":["harness"]}`),
				mcpToolDef("diff_harness_rules", "Preview a non-destructive merge diff against a harness rule file (read-only).", `{"type":"object","properties":{"harness":{"type":"string"},"mode":{"type":"string"}},"required":["harness"]}`),
				mcpToolDef("get_mount_status", "Inspect `.agent-rules/` virtual mount status for a workspace.", `{"type":"object","properties":{"workspace":{"type":"string"}}}`),
			]),
		]));
	}

	if (method == "tools/call")
	{
		auto toolName = getStr(params, "name");
		JSONValue args = ("arguments" in params.object) !is null ? params["arguments"] : JSONValue.emptyObject;
		JSONValue payload;
		switch (toolName)
		{
		case "get_install_prompt":
			payload = JSONValue(["prompt": JSONValue(buildInstallPrompt(cfg, getStr(args, "workspace")))]);
			break;
		case "get_rule_bundle":
			payload = buildRuleBundle(cfg, getStr(args, "workspace"), getStr(args, "org"), getBool(args, "includeSkills", false));
			break;
		case "read_rule_or_skill":
			payload = readLogicalRef(cfg, getStr(args, "ref"), getStr(args, "workspace"));
			break;
		case "inspect_harness_rules":
			payload = inspectToJson(inspectHarnessRules(cfg, getStr(args, "harness")));
			break;
		case "diff_harness_rules":
			payload = diffToJson(diffHarnessRules(cfg, getStr(args, "harness"), getStr(args, "mode", "managed-block")));
			break;
		case "get_mount_status":
			payload = mountResultToJson(inspectMountStatus(getStr(args, "workspace")));
			break;
		default:
			return jsonRpcError(id, -32601, "Unknown tool: " ~ toolName);
		}
		return jsonRpcResult(id, JSONValue([
			"content": JSONValue([
				JSONValue(["type": JSONValue("text"), "text": JSONValue(payload.toPrettyString())]),
			]),
			"isError": JSONValue(false),
		]));
	}

	return jsonRpcError(id, -32601, "Method not found: " ~ method);
}

private JSONValue mcpToolDef(string name, string desc, string schemaJson)
{
	return JSONValue([
		"name": JSONValue(name),
		"description": JSONValue(desc),
		"inputSchema": parseJSON(schemaJson),
	]);
}

private JSONValue jsonRpcResult(JSONValue id, JSONValue result)
{
	JSONValue r = JSONValue.emptyObject;
	r["jsonrpc"] = "2.0";
	r["id"] = id;
	r["result"] = result;
	return r;
}

private JSONValue jsonRpcError(JSONValue id, long code, string msg)
{
	JSONValue r = JSONValue.emptyObject;
	r["jsonrpc"] = "2.0";
	r["id"] = id;
	r["error"] = JSONValue(["code": JSONValue(code), "message": JSONValue(msg)]);
	return r;
}

private JSONValue readBoundFile(string logicalRef, string rootDir, string relPath)
{
	auto cleanRel = relPath.strip.replace("\\", "/");
	if (!cleanRel.length || cleanRel.startsWith("/") || cleanRel.canFind(":") || cleanRel.canFind(".."))
	{
		return JSONValue([
			"ok": JSONValue(false),
			"ref": JSONValue(logicalRef),
			"error": JSONValue("Path escapes root boundary."),
		]);
	}
	auto baseNorm = buildNormalizedPath(rootDir);
	auto full = buildNormalizedPath(baseNorm, cleanRel);
	auto relBack = relativePath(full, baseNorm);
	if (!relBack.length || relBack.startsWith(".."))
	{
		return JSONValue([
			"ok": JSONValue(false),
			"ref": JSONValue(logicalRef),
			"error": JSONValue("Resolved path escapes root boundary."),
		]);
	}
	if (!exists(full) || !isFile(full))
	{
		return JSONValue([
			"ok": JSONValue(false),
			"ref": JSONValue(logicalRef),
			"path": JSONValue(full),
			"error": JSONValue("File does not exist."),
		]);
	}
	auto content = safeReadBounded(full, 256 * 1024);
	return JSONValue([
		"ok": JSONValue(true),
		"ref": JSONValue(logicalRef),
		"path": JSONValue(full),
		"bytes": JSONValue(cast(long) content.length),
		"sha256": JSONValue(sha256Hex(content)),
		"content": JSONValue(content),
	]);
}

private string safeReadBounded(string path, size_t maxBytes)
{
	try
	{
		auto txt = readText(path);
		if (txt.length > maxBytes)
			return txt[0 .. maxBytes] ~ "\n\n... (truncated)";
		return txt;
	}
	catch (Exception)
	{
		return "";
	}
}

private ptrdiff_t indexOfChar(string s, char ch)
{
	foreach (i, c; s)
		if (c == ch)
			return cast(ptrdiff_t) i;
	return -1;
}

private string baseNameOrDefault(string p, string def)
{
	import std.path : baseName;
	return p.length ? baseName(p) : def;
}

unittest
{
	import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;

	auto tmp = buildPath(tempDir(), "arm-bundle-test");
	if (exists(tmp))
		rmdirRecurse(tmp);
	auto canon = buildPath(tmp, "github.com", "dev-centr", "agent-rules");
	mkdirRecurse(buildPath(canon, "skills", "demo-skill"));
	write(buildPath(canon, "user.md"), "# Canon rules\n");
	write(buildPath(canon, "skills", "demo-skill", "SKILL.md"), "---\nname: demo-skill\n---\nHello skill\n");
	scope (exit)
		if (exists(tmp))
			rmdirRecurse(tmp);

	RulesConfig cfg;
	cfg.codeRoot = tmp;
	cfg.rulesRepoPath = canon;
	cfg.harnessMdPath = buildPath(tmp, "harness.md");
	cfg.ipcPort = 17355;

	auto b = buildRuleBundle(cfg, "", "", true);
	assert(b["layers"].array.length == 9);
	assert(b["skills"].array.length == 1);

	auto okRead = readLogicalRef(cfg, "canonical/user.md");
	assert(okRead["ok"].type == JSONType.true_ && okRead["content"].str.canFind("Canon rules"));

	auto badRead = readLogicalRef(cfg, "canonical/../../secret.txt");
	assert(badRead["ok"].type == JSONType.false_);

	auto mcpInit = handleStatelessMcpJsonRpc(cfg, `{"jsonrpc":"2.0","id":1,"method":"initialize"}`);
	assert(mcpInit["result"]["protocolVersion"].str == "2026-07-28");
	auto mcpCall = handleStatelessMcpJsonRpc(cfg, `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_rule_or_skill","arguments":{"ref":"skill:demo-skill"}}}`);
	assert(mcpCall["result"]["isError"].type == JSONType.false_);
}
