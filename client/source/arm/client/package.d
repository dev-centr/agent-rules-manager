/// agent-rules-manager:client -- talk to the Agent Rules Manager engine from D without shelling out.
module arm.client;

public import arm.client.protocol;
public import arm.client.transport : EngineUnavailable;

import std.json;
import arm.client.transport;

/// An error returned by the engine (JSON-RPC error object).
class ArmError : Exception
{
	long code;

	this(long code, string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
		this.code = code;
	}
}

/// Synchronous client. One instance per thread.
final class ArmClient
{
	private string address_;
	private Connection conn;
	private LineReader reader;
	private long nextId = 1;

	this(string address = null)
	{
		address_ = address.length ? address : ipcAddress();
	}

	string address() const
	{
		return address_;
	}

	void connect(uint timeoutMs = 2000)
	{
		if (conn !is null)
			return;
		conn = openConnection(address_, timeoutMs);
		reader = LineReader(conn);
	}

	bool tryConnect(uint timeoutMs = 500)
	{
		try
		{
			connect(timeoutMs);
			return true;
		}
		catch (EngineUnavailable)
		{
			return false;
		}
	}

	void close()
	{
		if (conn !is null)
		{
			conn.close();
			conn = null;
		}
	}

	JSONValue call(string method, JSONValue params = JSONValue.emptyObject)
	{
		connect();
		JSONValue req = JSONValue.emptyObject;
		req["jsonrpc"] = "2.0";
		req["id"] = nextId++;
		req["method"] = method;
		req["params"] = params;
		auto line = req.toString() ~ "\n";
		conn.writeAll(cast(const(ubyte)[]) line);
		long extraMs;
		if (params.type == JSONType.object)
			if (auto w = "waitMs" in params.object)
				if (w.type == JSONType.integer)
					extraMs = w.integer;
		immutable base = rpcTimeoutMs();
		conn.setReadTimeout(base > 0 ? cast(uint)(base + (extraMs > 0 ? extraMs : 0)) : 0);
		string resp;
		try
			resp = reader.readLine();
		catch (EngineUnavailable e)
		{
			close();
			throw e;
		}
		if (resp is null)
		{
			close();
			throw new EngineUnavailable("the Agent Rules Manager engine closed the connection");
		}
		auto j = parseJSON(resp);
		if (auto e = "error" in j)
		{
			long code = -32000;
			if (auto c = "code" in *e)
				code = c.integer;
			string msg = "error";
			if (auto m = "message" in *e)
				msg = m.str;
			throw new ArmError(code, msg);
		}
		if (auto r = "result" in j)
			return *r;
		return JSONValue(null);
	}

	JSONValue status(bool fetch = false, string repo = "")
	{
		JSONValue p = JSONValue.emptyObject;
		if (fetch)
			p["fetch"] = true;
		if (repo.length)
			p["repo"] = repo;
		return call("status.get", p);
	}

	JSONValue eventsSince(long since, long waitMs = 0)
	{
		JSONValue p = JSONValue.emptyObject;
		p["since"] = since;
		p["waitMs"] = waitMs;
		return call("events.since", p);
	}

	private static string enginePidHint()
	{
		import std.conv : to;
		import std.file : exists, readText;
		import std.path : buildPath;

		try
		{
			auto lock = buildPath(stateDir(), "engine.json");
			if (exists(lock))
			{
				auto j = parseJSON(readText(lock));
				if (auto p = "pid" in j)
					return " (pid " ~ p.integer.to!string ~ ")";
			}
		}
		catch (Exception)
		{
		}
		return "";
	}

	static long rpcTimeoutMs()
	{
		import std.conv : to;
		import std.process : environment;

		auto v = environment.get("AGENT_RULES_RPC_TIMEOUT_SEC", "");
		if (v.length)
		{
			try
				return v.to!long * 1000;
			catch (Exception)
			{
			}
		}
		return 30_000;
	}

	static ArmClient connectOrStart(string enginePath, string address = null, uint timeoutMs = 10_000)
	{
		import core.thread : Thread;
		import core.time : msecs, MonoTime;

		auto c = new ArmClient(address);
		if (c.tryConnect())
			return c;
		if (addressInUse(c.address))
		{
			if (c.tryConnect(5000))
				return c;
			throw new EngineUnavailable("an Agent Rules Manager engine owns " ~ c.address ~ enginePidHint()
				~ " but is not answering");
		}
		spawnDetached([enginePath, "engine", "run"]);
		auto deadline = MonoTime.currTime + timeoutMs.msecs;
		while (MonoTime.currTime < deadline)
		{
			Thread.sleep(100.msecs);
			if (c.tryConnect())
				return c;
		}
		throw new EngineUnavailable("started the Agent Rules Manager engine but it did not answer on " ~ c.address);
	}
}
