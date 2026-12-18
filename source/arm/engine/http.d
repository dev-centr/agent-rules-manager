/// Loopback HTTP + SSE for `/v1/...` plus legacy `rulesd` compatibility routes.
module arm.engine.http;

import core.atomic : atomicOp;
import core.thread : Thread;
import core.time : msecs;
import std.algorithm.searching : canFind;
import std.array : split;
import std.conv : to;
import std.json;
import std.process : environment;
import std.socket;
import std.string : startsWith, strip, toLower;
import std.uri : decodeComponent;

import arm.bundle : handleStatelessMcpJsonRpc;
import arm.client.protocol : armVersion, clientHeader;
import arm.config : resolveProfileId;
import arm.repos : stateFilePath;
import arm.engine.httpd;
import arm.engine.ipc : openClients;
import arm.engine.rpc : Dispatcher, errorObject;
import arm.engine.state : EngineState;
import arm.model : ErrCode, getLong, RpcError;

string[] allowedOrigins(ushort port)
{
	auto p = port.to!string;
	string[] o = [
		"http://127.0.0.1:" ~ p, "http://localhost:" ~ p,
		"http://127.0.0.1:1440", "http://localhost:1440",
		"tauri://localhost", "http://tauri.localhost", "https://tauri.localhost",
	];
	foreach (x; environment.get("AGENT_RULES_ALLOWED_ORIGINS", "").split(","))
		if (x.strip.length)
			o ~= x.strip;
	return o;
}

string[2] guard(const Request r, ushort port)
{
	auto p = port.to!string;
	auto host = r.header("host").toLower;
	if (!(host == "127.0.0.1:" ~ p || host == "localhost:" ~ p || host == "[::1]:" ~ p))
		return ["421", "Host must be 127.0.0.1:" ~ p ~ " or localhost:" ~ p];
	auto origin = r.header("origin");
	if (origin.length && !allowedOrigins(port).canFind(origin))
		return ["403", "Origin " ~ origin ~ " is not allowed"];
	if (r.method == "POST" && r.path.startsWith("/v1/"))
	{
		// Allow standard Stateless Streamable HTTP MCP clients on read-only /v1/mcp without custom header.
		if (r.path != "/v1/mcp" && !r.header(clientHeader).length)
			return ["403", "mutating requests need the " ~ clientHeader ~ " header"];
		if (!r.header("content-type").toLower.startsWith("application/json"))
			return ["415", "mutating requests need Content-Type: application/json"];
	}
	return ["", ""];
}

private int statusFor(long code)
{
	switch (code)
	{
	case ErrCode.notFound:
	case ErrCode.methodNotFound:
		return 404;
	case ErrCode.invalidParams:
	case ErrCode.parse:
	case ErrCode.invalidRequest:
		return 400;
	case ErrCode.conflict:
	case ErrCode.guardBlocked:
		return 409;
	default:
		return 500;
	}
}

string[2] route(string method, string path)
{
	string[] seg;
	foreach (s; path.split("/"))
		if (s.length)
		{
			try
				seg ~= decodeComponent(s);
			catch (Exception)
				seg ~= s;
		}
	if (seg.length < 2 || seg[0] != "v1")
		return ["", ""];
	auto rest = seg[1 .. $];
	if (method == "GET")
	{
		if (rest == ["engine"]) return ["engine.info", ""];
		if (rest == ["status"]) return ["status.get", ""];
		if (rest == ["repos"]) return ["repos.list", ""];
		if (rest == ["harnesses"]) return ["harnesses.list", ""];
		if (rest.length == 2 && rest[0] == "harnesses") return ["harnesses.show", rest[1]];
		if (rest.length == 3 && rest[0] == "harnesses" && rest[2] == "rules") return ["harnesses.inspectRules", rest[1]];
		if (rest == ["skills"]) return ["skills.matrix", ""];
		if (rest == ["layers"]) return ["layers.list", ""];
		if (rest == ["workspace"]) return ["workspace.status", ""];
		if (rest == ["config"]) return ["config.get", ""];
		if (rest == ["events"]) return ["events.sse", ""];
		if (rest == ["bootstrap"]) return ["bootstrap.get", ""];
		if (rest == ["install-prompt"]) return ["installPrompt.get", ""];
		if (rest == ["bundle"]) return ["bundle.get", ""];
		if (rest == ["read"]) return ["bundle.read", ""];
		if (rest == ["mount", "status"]) return ["mount.status", ""];
		if (rest == ["utcp.json"]) return ["utcp.manual", ""];
		return ["", ""];
	}
	if (method == "POST")
	{
		if (rest == ["engine", "shutdown"] || rest == ["engine", "stop"]) return ["engine.shutdown", ""];
		if (rest == ["repos", "fetch"]) return ["repos.fetch", ""];
		if (rest == ["repos", "guard"]) return ["repos.guard", ""];
		if (rest == ["repos", "pull"]) return ["repos.pull", ""];
		if (rest == ["repos", "push"]) return ["repos.push", ""];
		if (rest == ["harnesses", "sync"]) return ["harnesses.sync", ""];
		if (rest.length == 4 && rest[0] == "harnesses" && rest[2] == "rules" && rest[3] == "diff") return ["harnesses.diffRules", rest[1]];
		if (rest.length == 4 && rest[0] == "harnesses" && rest[2] == "rules" && rest[3] == "apply") return ["harnesses.applyRules", rest[1]];
		if (rest == ["workspace", "clean"]) return ["workspace.cleanScratch", ""];
		if (rest == ["compose"]) return ["compose.run", ""];
		if (rest == ["config"]) return ["config.update", ""];
		if (rest == ["files", "read"]) return ["file.read", ""];
		if (rest == ["bootstrap"]) return ["bootstrap.generate", ""];
		if (rest == ["mount"]) return ["mount.apply", ""];
		if (rest == ["unmount"]) return ["mount.unmount", ""];
		if (rest == ["mcp"]) return ["mcp.stateless", ""];
		return ["", ""];
	}
	return ["", ""];
}

final class HttpApi
{
	private Dispatcher d;
	private EngineState state;
	private ushort port;
	private Socket listener;

	this(Dispatcher d, EngineState state, ushort port)
	{
		this.d = d;
		this.state = state;
		this.port = port;
	}

	void start()
	{
		listener = new Socket(AddressFamily.INET, SocketType.STREAM);
		listener.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, 1);
		listener.bind(new InternetAddress("127.0.0.1", port));
		listener.listen(64);
		auto t = new Thread(&acceptLoop);
		t.isDaemon = true;
		t.start();
	}

	void stop()
	{
		if (listener !is null)
		{
			try
				listener.close();
			catch (Exception)
			{
			}
		}
	}

	private void acceptLoop()
	{
		state.attachThread();
		while (true)
		{
			Socket s;
			try
				s = listener.accept();
			catch (Exception)
			{
				Thread.sleep(50.msecs);
				continue;
			}
			spawnHandle(s);
		}
	}

	private void spawnHandle(Socket s)
	{
		auto t = new Thread(() { handle(s); });
		t.isDaemon = true;
		t.start();
	}

	private string[string] cors(const Request r)
	{
		string[string] h;
		auto o = r.header("origin");
		if (o.length && allowedOrigins(port).canFind(o))
		{
			h["Access-Control-Allow-Origin"] = o;
			h["Vary"] = "Origin";
		}
		return h;
	}

	private void handle(Socket s)
	{
		state.attachThread();
		scope (exit)
			closeQuietly(s);
		Request r;
		try
		{
			if (!readRequest(s, r))
				return;
			auto g = guard(r, port);
			if (g[0].length)
			{
				sendError(s, r, g[0].to!int, ErrCode.invalidRequest, g[1]);
				return;
			}
			if (r.method == "OPTIONS")
			{
				auto h = cors(r);
				h["Access-Control-Allow-Methods"] = "GET, POST, OPTIONS";
				h["Access-Control-Allow-Headers"] = "Content-Type, " ~ clientHeader;
				respond(s, 204, "text/plain", "", h);
				return;
			}

			// Legacy rulesd endpoints for backward compatibility
			if (!r.path.startsWith("/v1/"))
			{
				if (handleLegacy(s, r))
					return;
			}

			auto rt = route(r.method, r.path);
			if (!rt[0].length)
			{
				sendError(s, r, 404, ErrCode.methodNotFound, "no route " ~ r.method ~ " " ~ r.path);
				return;
			}
			if (rt[0] == "events.sse")
			{
				sse(s, r);
				return;
			}
			if (rt[0] == "mcp.stateless")
			{
				auto mcpRes = handleStatelessMcpJsonRpc(state.readConfig(), r.body_);
				if (mcpRes.type == JSONType.object && mcpRes.object.length == 0)
				{
					respond(s, 204, "text/plain", "", cors(r));
					return;
				}
				respond(s, 200, "application/json", mcpRes.toString(), cors(r));
				return;
			}

			JSONValue params = JSONValue.emptyObject;
			if (r.method == "POST" && r.body_.strip.length)
			{
				try
					params = parseJSON(r.body_);
				catch (Exception e)
				{
					sendError(s, r, 400, ErrCode.parse, "invalid JSON body: " ~ e.msg);
					return;
				}
				if (params.type != JSONType.object)
					params = JSONValue.emptyObject;
			}
			if (rt[1].length)
				params["name"] = rt[1];
			if (r.method == "GET")
			{
				foreach (qk; ["repo", "read", "workspace", "org", "ref", "mode", "out"])
				{
					auto qv = r.param(qk);
					if (qv.length)
						params[qk] = qv;
				}
				if (r.param("fetch") == "true")
					params["fetch"] = true;
				if (r.param("refresh") == "false")
					params["refresh"] = false;
				if (r.param("includeSkills") == "true")
					params["includeSkills"] = true;
			}
			auto result = d.dispatch(rt[0], params, "http");
			respond(s, 200, "application/json", result.toString(), cors(r));
		}
		catch (RpcError e)
			sendError(s, r, statusFor(e.code), e.code, e.msg);
		catch (Exception e)
		{
			try
				sendError(s, r, 500, ErrCode.domain, e.msg);
			catch (Exception)
			{
			}
		}
	}

	private bool handleLegacy(Socket s, const Request r)
	{
		if (r.path == "/health")
		{
			respond(s, 200, "application/json", `{"ok":true}`, cors(r));
			return true;
		}
		if (r.path == "/status")
		{
			auto cfg = state.readConfig();
			auto payload = JSONValue([
				"status": JSONValue(state.watchStatus()),
				"dirty": JSONValue(state.isDirty()),
				"profile": JSONValue(resolveProfileId(cfg, state.hostname())),
				"hostname": JSONValue(state.hostname()),
				"error": JSONValue(state.lastError()),
				"auto_push": JSONValue(cfg.autoPush),
				"sync": state.reposLegacyJson(),
			]);
			respond(s, 200, "application/json", payload.toString(), cors(r));
			return true;
		}
		if (r.path == "/sync")
		{
			if (r.method == "POST")
				state.refreshLocal(true);
			else
				state.refreshLocal(false);
			auto cfg = state.readConfig();
			auto payload = JSONValue([
				"ok": JSONValue(true),
				"auto_push": JSONValue(cfg.autoPush),
				"state_file": JSONValue(stateFilePath()),
				"repos": state.reposLegacyJson(),
			]);
			respond(s, 200, "application/json", payload.toString(), cors(r));
			return true;
		}
		if (r.path == "/compose")
		{
			auto res = d.dispatch("compose.run", JSONValue.emptyObject, "http-legacy");
			respond(s, 200, "application/json", res.toString(), cors(r));
			return true;
		}
		if (r.path == "/debug")
		{
			auto cfg = state.readConfig();
			auto payload = JSONValue([
				"version": JSONValue(armVersion),
				"hostname": JSONValue(state.hostname()),
				"profile": JSONValue(resolveProfileId(cfg, state.hostname())),
				"code_root": JSONValue(cfg.codeRoot),
				"rules_repo_path": JSONValue(cfg.rulesRepoPath),
				"composed_path": JSONValue(cfg.composedPath),
				"ipc_port": JSONValue(cfg.ipcPort),
				"status": JSONValue(state.watchStatus()),
				"dirty": JSONValue(state.isDirty()),
				"error": JSONValue(state.lastError()),
			]);
			respond(s, 200, "application/json", payload.toString(), cors(r));
			return true;
		}
		return false;
	}

	private void sendError(Socket s, const Request r, int status, long code, string msg)
	{
		JSONValue j = JSONValue.emptyObject;
		j["error"] = errorObject(code, msg);
		respond(s, status, "application/json", j.toString(), cors(r));
	}

	private void sse(Socket s, const Request r)
	{
		atomicOp!"+="(openClients, 1);
		scope (exit)
			atomicOp!"-="(openClients, 1);
		long since;
		auto lastId = r.header("last-event-id");
		try
			since = lastId.length ? lastId.to!long : r.param("since", "0").to!long;
		catch (Exception)
			since = 0;
		string h = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: close\r\n";
		foreach (k, v; cors(r))
			h ~= k ~ ": " ~ v ~ "\r\n";
		sendAll(s, h ~ "\r\n");
		try
		{
			while (true)
			{
				auto batch = state.eventsSince(since, 15_000);
				auto evs = batch["events"].array;
				if (!evs.length)
				{
					sendAll(s, ": ping\n\n");
					continue;
				}
				string buf;
				foreach (e; evs)
				{
					auto sq = getLong(e, "seq");
					buf ~= "id: " ~ sq.to!string ~ "\nevent: " ~ e["type"].str ~ "\ndata: " ~ e.toString() ~ "\n\n";
					since = sq;
				}
				sendAll(s, buf);
			}
		}
		catch (Exception)
		{
		}
	}
}

unittest
{
	Request r;
	r.method = "POST";
	r.path = "/v1/repos/fetch";
	r.headers["host"] = "127.0.0.1:17355";
	assert(guard(r, 17355)[0] == "403");
	r.headers["x-agent-rules-client"] = "test";
	assert(guard(r, 17355)[0] == "415");
	r.headers["content-type"] = "application/json";
	assert(guard(r, 17355)[0] == "");
	r.headers["origin"] = "https://evil.example";
	assert(guard(r, 17355)[0] == "403");
	r.headers["origin"] = "tauri://localhost";
	assert(guard(r, 17355)[0] == "");
	r.headers["host"] = "evil.example:17355";
	assert(guard(r, 17355)[0] == "421");

	assert(route("GET", "/v1/status") == ["status.get", ""]);
	assert(route("GET", "/v1/harnesses/antigravity") == ["harnesses.show", "antigravity"]);
	assert(route("GET", "/v1/harnesses/antigravity/rules") == ["harnesses.inspectRules", "antigravity"]);
	assert(route("POST", "/v1/harnesses/antigravity/rules/diff") == ["harnesses.diffRules", "antigravity"]);
	assert(route("POST", "/v1/harnesses/antigravity/rules/apply") == ["harnesses.applyRules", "antigravity"]);
	assert(route("POST", "/v1/repos/guard") == ["repos.guard", ""]);
	assert(route("POST", "/v1/harnesses/sync") == ["harnesses.sync", ""]);
	assert(route("GET", "/v1/bootstrap") == ["bootstrap.get", ""]);
	assert(route("GET", "/v1/install-prompt") == ["installPrompt.get", ""]);
	assert(route("GET", "/v1/bundle") == ["bundle.get", ""]);
	assert(route("GET", "/v1/utcp.json") == ["utcp.manual", ""]);
	assert(route("POST", "/v1/mcp") == ["mcp.stateless", ""]);

	Request mcpReq;
	mcpReq.method = "POST";
	mcpReq.path = "/v1/mcp";
	mcpReq.headers["host"] = "127.0.0.1:17355";
	mcpReq.headers["content-type"] = "application/json";
	assert(guard(mcpReq, 17355)[0] == "");
}
