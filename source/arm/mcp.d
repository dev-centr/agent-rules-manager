/// `agent-rules mcp`: Model Context Protocol (MCP) server over stdio (JSON-RPC 2.0)
/// for remote or shell-less callers. Shell-capable local harnesses should prefer
/// `agent-rules ... -json` and `state.kdl`.
module arm.mcp;

import std.file : thisExePath;
import std.json;
import std.stdio : readln, stdout, writeln;
import std.string : strip;

import arm.bootstrap : buildInstallPrompt;
import arm.bundle : buildRuleBundle, readLogicalRef;
import arm.client;
import arm.config : loadOrDefaultConfig;
import arm.model : getBool, getLong, getStr;
import arm.mount : inspectMountStatus, mountResultToJson;
import arm.rules_merge : diffHarnessRules, diffToJson, inspectHarnessRules, inspectToJson;

private immutable string serverInstructions =
	"Agent Rules Manager catalogs, guards, and syncs layered agent rules, skills, and AgentWorkspace scratch state.\n" ~
	"Always inspect `arm_repos_guard` before pulling remote agent-rules changes (`arm_repos_pull` enforces rules-supply-chain-guard).\n" ~
	"Never delete AgentWorkspace utilities/, sessions/, or spill roots.";

private immutable string toolsJson = q"JSON
[
  {
    "name": "arm_status",
    "description": "Return full Agent Rules Manager status across repos, harnesses, skill audit matrix, 9-layer stack, prereqs, and AgentWorkspace.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "fetch": { "type": "boolean", "description": "Fetch remote git refs before reporting." },
        "repo": { "type": "string", "description": "Optional repository path for Project/Org layer resolution." }
      }
    }
  },
  {
    "name": "arm_repos_fetch",
    "description": "Fetch remote refs (`git fetch --tags --prune origin`) for one or all agent-rules repos without pulling.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "repo": { "type": "string", "description": "Optional repo name or path filter." }
      }
    }
  },
  {
    "name": "arm_repos_guard",
    "description": "Run rules-supply-chain-guard on incoming HEAD..@{u} commits and diff before pulling.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "repo": { "type": "string", "description": "Repository name or path." }
      },
      "required": ["repo"]
    }
  },
  {
    "name": "arm_repos_pull",
    "description": "Fast-forward pull an agent-rules repo after passing rules-supply-chain-guard.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "repo": { "type": "string" },
        "allowOverride": { "type": "boolean", "description": "Override a blocked guard only after explicit human approval." }
      },
      "required": ["repo"]
    }
  },
  {
    "name": "arm_harnesses_sync",
    "description": "Deterministically link/repair skill junctions and stamp harness.md for a harness (or all configured harnesses).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "harness": { "type": "string", "description": "Harness name (e.g. antigravity, cursor)." },
        "all": { "type": "boolean" },
        "dryRun": { "type": "boolean" }
      }
    }
  },
  {
    "name": "arm_workspace_status",
    "description": "Inspect AgentWorkspace health, utilities/, temp/scratch/ buckets, sessions/, and read-only spill roots.",
    "inputSchema": { "type": "object", "properties": {} }
  },
  {
    "name": "arm_install_prompt",
    "description": "Return the universal seed prompt for bootstrapping an AI agent/harness across all 9 rule layers and 3 sandboxed workflows (daemon-free).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "workspace": { "type": "string", "description": "Optional workspace path." }
      }
    }
  },
  {
    "name": "arm_rule_bundle",
    "description": "Aggregate effective 9-layer policy files with provenance SHAs/tags for strict-sandbox or shell-less callers (daemon-free).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "workspace": { "type": "string" },
        "org": { "type": "string" },
        "includeSkills": { "type": "boolean" }
      }
    }
  },
  {
    "name": "arm_read_rule",
    "description": "Read a specific logical rule or skill file (`canonical/...`, `personal/...`, `org:<owner>/...`, `skill:<name>`, `bootstrap`, `install-prompt`).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "ref": { "type": "string" },
        "workspace": { "type": "string" }
      },
      "required": ["ref"]
    }
  },
  {
    "name": "arm_inspect_harness_rules",
    "description": "Inspect current on-disk harness rules, permissions, and user customizations without modifying disk.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "harness": { "type": "string" }
      },
      "required": ["harness"]
    }
  },
  {
    "name": "arm_diff_harness_rules",
    "description": "Preview a non-destructive merge diff against a harness's rules file (read-only).",
    "inputSchema": {
      "type": "object",
      "properties": {
        "harness": { "type": "string" },
        "mode": { "type": "string" }
      },
      "required": ["harness"]
    }
  },
  {
    "name": "arm_mount_status",
    "description": "Inspect `.agent-rules/` workspace mount status and gitignore protection.",
    "inputSchema": {
      "type": "object",
      "properties": {
        "workspace": { "type": "string" }
      }
    }
  }
]
JSON";

int runMcp()
{
	ArmClient client;

	ArmClient ensureClient()
	{
		if (client is null)
			client = ArmClient.connectOrStart(thisExePath());
		return client;
	}

	string line;
	while ((line = readln()) !is null)
	{
		auto trimmed = line.strip;
		if (!trimmed.length)
			continue;

		JSONValue req;
		try
			req = parseJSON(trimmed);
		catch (Exception e)
		{
			writeError(JSONValue(null), -32700, "Parse error: " ~ e.msg);
			continue;
		}
		if (req.type != JSONType.object)
			continue;

		auto method = getStr(req, "method");
		auto hasId = ("id" in req.object) !is null;
		JSONValue id = hasId ? req["id"] : JSONValue(null);
		JSONValue params = JSONValue.emptyObject;
		if (auto p = "params" in req.object)
			params = *p;

		if (method == "notifications/initialized" || !hasId)
			continue;

		try
		{
			if (method == "initialize")
			{
				JSONValue res = JSONValue([
					"protocolVersion": JSONValue("2024-11-05"),
					"capabilities": JSONValue([
						"tools": JSONValue.emptyObject,
					]),
					"serverInfo": JSONValue([
						"name": JSONValue("agent-rules"),
						"version": JSONValue(armVersion),
					]),
					"instructions": JSONValue(serverInstructions),
				]);
				writeResult(id, res);
			}
			else if (method == "ping")
			{
				writeResult(id, JSONValue.emptyObject);
			}
			else if (method == "tools/list")
			{
				writeResult(id, JSONValue(["tools": parseJSON(toolsJson)]));
			}
			else if (method == "tools/call")
			{
				auto toolName = getStr(params, "name");
				JSONValue args = JSONValue.emptyObject;
				if (auto a = "arguments" in params.object)
					args = *a;
				JSONValue payload;
				switch (toolName)
				{
				case "arm_install_prompt":
					payload = JSONValue(["prompt": JSONValue(buildInstallPrompt(loadOrDefaultConfig(), getStr(args, "workspace")))]);
					break;
				case "arm_rule_bundle":
					payload = buildRuleBundle(loadOrDefaultConfig(), getStr(args, "workspace"), getStr(args, "org"), getBool(args, "includeSkills", false));
					break;
				case "arm_read_rule":
					payload = readLogicalRef(loadOrDefaultConfig(), getStr(args, "ref"), getStr(args, "workspace"));
					break;
				case "arm_inspect_harness_rules":
					payload = inspectToJson(inspectHarnessRules(loadOrDefaultConfig(), getStr(args, "harness")));
					break;
				case "arm_diff_harness_rules":
					payload = diffToJson(diffHarnessRules(loadOrDefaultConfig(), getStr(args, "harness"), getStr(args, "mode", "managed-block")));
					break;
				case "arm_mount_status":
					payload = mountResultToJson(inspectMountStatus(getStr(args, "workspace", ".")));
					break;
				case "arm_status":
					payload = ensureClient().status(getBool(args, "fetch"), getStr(args, "repo"));
					break;
				case "arm_repos_fetch":
					payload = ensureClient().call("repos.fetch", args);
					break;
				case "arm_repos_guard":
					payload = ensureClient().call("repos.guard", args);
					break;
				case "arm_repos_pull":
					payload = ensureClient().call("repos.pull", args);
					break;
				case "arm_harnesses_sync":
					payload = ensureClient().call("harnesses.sync", args);
					break;
				case "arm_workspace_status":
					payload = ensureClient().call("workspace.status", args);
					break;
				default:
					writeError(id, -32601, "Unknown tool: " ~ toolName);
					continue;
				}
				JSONValue contentItem = JSONValue([
					"type": JSONValue("text"),
					"text": JSONValue(payload.toPrettyString()),
				]);
				writeResult(id, JSONValue([
					"content": JSONValue([contentItem]),
					"isError": JSONValue(false),
				]));
			}
			else
			{
				writeError(id, -32601, "Method not found: " ~ method);
			}
		}
		catch (Exception e)
		{
			writeError(id, -32000, e.msg);
		}
	}
	if (client !is null)
		client.close();
	return 0;
}

private void writeResult(JSONValue id, JSONValue result)
{
	JSONValue resp = JSONValue.emptyObject;
	resp["jsonrpc"] = "2.0";
	resp["id"] = id;
	resp["result"] = result;
	writeln(resp.toString());
	stdout.flush();
}

private void writeError(JSONValue id, long code, string msg)
{
	JSONValue resp = JSONValue.emptyObject;
	resp["jsonrpc"] = "2.0";
	resp["id"] = id;
	resp["error"] = JSONValue([
		"code": JSONValue(code),
		"message": JSONValue(msg),
	]);
	writeln(resp.toString());
	stdout.flush();
}
