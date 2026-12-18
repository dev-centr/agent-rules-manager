/// `agent-rules mcp`: Model Context Protocol (MCP) server over stdio (JSON-RPC 2.0)
/// for remote or shell-less callers. Shell-capable local harnesses should prefer
/// `agent-rules ... -json` and `state.kdl`.
module arm.mcp;

import std.file : thisExePath;
import std.json;
import std.stdio : readln, stdout, writeln;
import std.string : strip;

import arm.client;
import arm.model : getBool, getLong, getStr;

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
				auto c = ensureClient();
				JSONValue payload;
				switch (toolName)
				{
				case "arm_status":
					payload = c.status(getBool(args, "fetch"), getStr(args, "repo"));
					break;
				case "arm_repos_fetch":
					payload = c.call("repos.fetch", args);
					break;
				case "arm_repos_guard":
					payload = c.call("repos.guard", args);
					break;
				case "arm_repos_pull":
					payload = c.call("repos.pull", args);
					break;
				case "arm_harnesses_sync":
					payload = c.call("harnesses.sync", args);
					break;
				case "arm_workspace_status":
					payload = c.call("workspace.status", args);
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
