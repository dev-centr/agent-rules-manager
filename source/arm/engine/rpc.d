/// JSON-RPC 2.0 dispatcher shared by pipe/UDS IPC, HTTP /v1/, and MCP.
module arm.engine.rpc;

import std.json;

import arm.client.protocol : apiVersion, armVersion;
import arm.config : configToJson;
import arm.engine.state : EngineState;
import arm.guard : guardReportToJson;
import arm.layers : readLayerFile;
import arm.model : ErrCode, getBool, getLong, getStr, iso, RpcError;
import arm.repos : reposToJson;

struct EngineInfo
{
	int pid;
	string pipe;
	ushort httpPort;
	string stateDir;
	string exePath;
	long startedAt;
}

JSONValue errorObject(long code, string message)
{
	JSONValue e = JSONValue.emptyObject;
	e["code"] = code;
	e["message"] = message;
	return e;
}

final class Dispatcher
{
	EngineState state;
	EngineInfo info;
	void delegate() onStop;

	this(EngineState state, EngineInfo info)
	{
		this.state = state;
		this.info = info;
	}

	JSONValue dispatch(string method, JSONValue params, string via)
	{
		state.attachThread();
		if (params.type != JSONType.object)
			params = JSONValue.emptyObject;

		switch (method)
		{
		case "engine.info":
			JSONValue r = JSONValue.emptyObject;
			r["name"] = "agent-rules";
			r["version"] = armVersion;
			r["apiVersion"] = apiVersion;
			r["pid"] = info.pid;
			r["pipe"] = info.pipe;
			r["httpPort"] = info.httpPort;
			r["stateDir"] = info.stateDir;
			r["exePath"] = info.exePath;
			r["startedAt"] = iso(info.startedAt);
			r["seq"] = state.currentSeq();
			r["watchStatus"] = state.watchStatus();
			r["tgcRegion"] = state.region.valid();
			return r;

		case "engine.shutdown":
		case "engine.stop":
			if (onStop !is null)
				onStop();
			JSONValue r = JSONValue.emptyObject;
			r["stopping"] = true;
			return r;

		case "status.get":
			return state.fullStatusJson(
				getBool(params, "refresh", false),
				getBool(params, "fetch", false),
				getStr(params, "repo")
			);

		case "events.since":
			auto wait = getLong(params, "waitMs");
			if (wait > 60_000)
				wait = 60_000;
			return state.eventsSince(getLong(params, "since"), wait);

		case "repos.list":
			return JSONValue(["repos": state.reposListJson(getBool(params, "refresh", false))]);

		case "repos.fetch":
			auto fetched = state.fetchRepos(getStr(params, "repo"));
			return JSONValue(["repos": reposToJson(fetched)]);

		case "repos.guard":
			auto repoRef = getStr(params, "repo");
			if (!repoRef.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'repo'");
			return guardReportToJson(state.guardRepo(repoRef));

		case "repos.pull":
			auto repoRef = getStr(params, "repo");
			if (!repoRef.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'repo'");
			return state.pullRepo(repoRef, getBool(params, "allowOverride", false));

		case "repos.push":
			auto repoRef = getStr(params, "repo");
			if (!repoRef.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'repo'");
			return state.pushRepoAction(repoRef);

		case "harnesses.list":
			return JSONValue(["harnesses": state.harnessesListJson(getBool(params, "refresh", false))]);

		case "harnesses.show":
			auto name = getStr(params, "name");
			if (!name.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'name'");
			return state.harnessShowJson(name);

		case "harnesses.sync":
			return state.syncHarnessesAction(
				getStr(params, "harness"),
				getBool(params, "all", false),
				getBool(params, "fetch", false),
				getBool(params, "push", false),
				getBool(params, "dryRun", false),
				getBool(params, "force", false)
			);

		case "skills.matrix":
			return state.skillsMatrixJson(getBool(params, "refresh", false));

		case "layers.list":
			return state.layersJson(getStr(params, "repo"), getStr(params, "read"));

		case "file.read":
			auto p = getStr(params, "path");
			if (!p.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'path'");
			return JSONValue([
				"path": JSONValue(p),
				"content": JSONValue(readLayerFile(p)),
			]);

		case "workspace.status":
			return state.workspaceJson(getBool(params, "refresh", false));

		case "workspace.cleanScratch":
			auto days = cast(int) getLong(params, "olderThanDays", 14);
			return state.cleanScratchAction(days, getBool(params, "dryRun", false));

		case "compose.run":
			return state.composeAction();

		case "config.get":
			return state.configJson();

		case "config.update":
			return state.updateConfigAction(params);

		default:
			throw new RpcError(ErrCode.methodNotFound, "unknown method '" ~ method ~ "'");
		}
	}

	string handleLine(string line, string via)
	{
		state.attachThread();
		JSONValue id = JSONValue(null);
		JSONValue resp = JSONValue.emptyObject;
		resp["jsonrpc"] = "2.0";
		try
		{
			JSONValue req;
			try
				req = parseJSON(line);
			catch (Exception e)
				throw new RpcError(ErrCode.parse, "invalid JSON: " ~ e.msg);
			if (req.type != JSONType.object)
				throw new RpcError(ErrCode.invalidRequest, "request must be an object");
			if (auto i = "id" in req.object)
				id = *i;
			auto method = getStr(req, "method");
			if (!method.length)
				throw new RpcError(ErrCode.invalidRequest, "missing method");
			JSONValue params = JSONValue.emptyObject;
			if (auto p = "params" in req.object)
				params = *p;
			resp["id"] = id;
			resp["result"] = dispatch(method, params, via);
		}
		catch (RpcError e)
		{
			resp["id"] = id;
			resp["error"] = errorObject(e.code, e.msg);
		}
		catch (Exception e)
		{
			resp["id"] = id;
			resp["error"] = errorObject(ErrCode.domain, e.msg);
		}
		return resp.toString();
	}
}
