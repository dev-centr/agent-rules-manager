/// JSON-RPC 2.0 dispatcher shared by pipe/UDS IPC, HTTP /v1/, and MCP.
module arm.engine.rpc;

import std.json;

import arm.bootstrap : bootstrapResultToJson, buildInstallPrompt, generateBootstrapDoc;
import arm.bundle : buildRuleBundle, buildUtcpManual, readLogicalRef;
import arm.client.protocol : apiVersion, armVersion;
import arm.config : configToJson;
import arm.engine.state : EngineState;
import arm.guard : guardReportToJson;
import arm.layers : readLayerFile;
import arm.model : ErrCode, getBool, getLong, getStr, iso, RpcError;
import arm.mount : inspectMountStatus, mountResultToJson, mountWorkspace, unmountWorkspace;
import arm.repos : reposToJson;
import arm.rules_merge : applyToJson, applyHarnessRules, diffHarnessRules, diffToJson, inspectHarnessRules, inspectToJson;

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

		case "bootstrap.get":
			auto cfg = state.readConfig();
			import std.file : exists, isFile, readText;
			import std.path : buildPath;
			auto outP = getStr(params, "out", buildPath(cfg.codeRoot, "AGENT-BOOTSTRAP.md"));
			if (exists(outP) && isFile(outP))
			{
				auto txt = readText(outP);
				return JSONValue([
					"exists": JSONValue(true),
					"outputPath": JSONValue(outP),
					"content": JSONValue(txt),
					"installPrompt": JSONValue(buildInstallPrompt(cfg, getStr(params, "workspace"))),
				]);
			}
			return bootstrapResultToJson(generateBootstrapDoc(cfg, outP));

		case "bootstrap.generate":
			auto cfg = state.readConfig();
			auto r = generateBootstrapDoc(cfg, getStr(params, "out"));
			state.recordEvent("bootstrap.generated", JSONValue(["outputPath": JSONValue(r.outputPath)]));
			return bootstrapResultToJson(r);

		case "installPrompt.get":
			auto cfg = state.readConfig();
			auto ws = getStr(params, "workspace");
			return JSONValue([
				"workspace": JSONValue(ws),
				"codeRoot": JSONValue(cfg.codeRoot),
				"bootstrapPath": JSONValue(cfg.codeRoot ~ (cfg.codeRoot.length ? "" : "")),
				"prompt": JSONValue(buildInstallPrompt(cfg, ws)),
			]);

		case "bundle.get":
			return buildRuleBundle(
				state.readConfig(),
				getStr(params, "workspace"),
				getStr(params, "org"),
				getBool(params, "includeSkills", false)
			);

		case "bundle.read":
			auto refStr = getStr(params, "ref");
			if (!refStr.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'ref'");
			return readLogicalRef(state.readConfig(), refStr, getStr(params, "workspace"));

		case "mount.status":
			return mountResultToJson(inspectMountStatus(getStr(params, "workspace", ".")));

		case "mount.apply":
			auto mr = mountWorkspace(
				state.readConfig(),
				getStr(params, "workspace", "."),
				getStr(params, "org"),
				getBool(params, "copy", false),
				getBool(params, "localExclude", false)
			);
			state.recordEvent("mount.applied", JSONValue(["workspace": JSONValue(mr.workspace), "ok": JSONValue(mr.ok)]));
			return mountResultToJson(mr);

		case "mount.unmount":
			auto ur = unmountWorkspace(getStr(params, "workspace", "."));
			state.recordEvent("mount.removed", JSONValue(["workspace": JSONValue(ur.workspace), "ok": JSONValue(ur.ok)]));
			return mountResultToJson(ur);

		case "harnesses.inspectRules":
			auto name = getStr(params, "name");
			if (!name.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'name'");
			return inspectToJson(inspectHarnessRules(state.readConfig(), name));

		case "harnesses.diffRules":
			auto name = getStr(params, "name");
			if (!name.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'name'");
			return diffToJson(diffHarnessRules(state.readConfig(), name, getStr(params, "mode", "managed-block"), getStr(params, "content")));

		case "harnesses.applyRules":
			auto name = getStr(params, "name");
			if (!name.length)
				throw new RpcError(ErrCode.invalidParams, "missing 'name'");
			auto ar = applyHarnessRules(
				state.readConfig(),
				name,
				getStr(params, "mode", "managed-block"),
				getStr(params, "content"),
				getBool(params, "yes", false)
			);
			if (ar.ok && ar.verified)
				state.refreshLocal(false);
			return applyToJson(ar);

		case "utcp.manual":
			return buildUtcpManual(info.httpPort);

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
