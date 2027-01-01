/// Headless Agent Rules Manager engine: owns background watch, repo sync, state.kdl,
/// loopback HTTP+SSE, and named-pipe/Unix-socket JSON-RPC.
module arm.engine.daemon;

import core.atomic : atomicLoad, atomicStore;
import core.thread : Thread;
import core.time : msecs;
import std.conv : to;
import std.datetime.systime : Clock;
import std.file : append, exists, getSize, mkdirRecurse, readText, remove, thisExePath, timeLastModified, write;
import std.json;
import std.path : buildPath;
import std.process : thisProcessID;

import arm.client.protocol;
import arm.client.transport : addressInUse;
import arm.compose : composeOnce, patchGlobalFromComposed, patchMachineFromComposed, resolveGlobalSourcePath;
import arm.config : detectHostname, loadOrDefaultConfig, resolveProfileId, RulesConfig;
import arm.engine.http : HttpApi;
import arm.engine.ipc : AddressInUse, startIpc;
import arm.engine.rpc : Dispatcher, EngineInfo;
import arm.engine.state : EngineState;
import arm.markers : parseComposed;
import arm.model : iso, nowMs;

private shared bool stopRequested;

private void logMsg(string dir, string msg)
{
	try
		append(buildPath(dir, "engine.log"), iso(nowMs()) ~ " " ~ msg ~ "\n");
	catch (Exception)
	{
	}
}

version (Windows)
{
	extern (Windows) int SetConsoleCtrlHandler(bool function(uint), bool);
	extern (Windows) bool consoleHandler(uint)
	{
		atomicStore(stopRequested, true);
		return true;
	}
}

private struct Stamp
{
	import std.datetime.systime : SysTime;

	SysTime mtime;
	ulong size;
}

private Stamp stampOf(string path)
{
	Stamp s;
	if (!path.length || !exists(path))
		return s;
	try
	{
		s.mtime = timeLastModified(path);
		s.size = getSize(path);
	}
	catch (Exception)
	{
	}
	return s;
}

private bool changed(Stamp a, Stamp b)
{
	return a.mtime != b.mtime || a.size != b.size;
}

int runEngine(string configPath = "", string codeRootOverride = "")
{
	atomicStore(stopRequested, false);
	auto dir = stateDir();
	mkdirRecurse(dir);
	auto pipeAddr = ipcAddress();
	if (addressInUse(pipeAddr))
	{
		logMsg(dir, "another agent-rules engine already owns " ~ pipeAddr);
		return 3;
	}

	auto cfg = loadOrDefaultConfig(configPath, codeRootOverride);
	auto hostname = detectHostname();
	auto state = new EngineState(cfg, hostname);
	state.attachThread();

	EngineInfo info;
	info.pid = thisProcessID;
	info.pipe = pipeAddr;
	info.stateDir = dir;
	info.exePath = thisExePath();
	info.startedAt = nowMs();

	auto d = new Dispatcher(state, info);
	d.onStop = () {
		atomicStore(stopRequested, true);
	};

	try
		startIpc(info.pipe, d);
	catch (AddressInUse e)
	{
		logMsg(dir, e.msg);
		return 3;
	}

	auto port = httpPort();
	HttpApi httpApi;
	if (port != 0)
	{
		try
		{
			httpApi = new HttpApi(d, state, port);
			httpApi.start();
			info.httpPort = port;
		}
		catch (Exception e)
			logMsg(dir, "HTTP API disabled: cannot bind 127.0.0.1:" ~ port.to!string ~ ": " ~ e.msg);
	}
	d.info = info;

	JSONValue lock = JSONValue.emptyObject;
	lock["pid"] = info.pid;
	lock["pipe"] = info.pipe;
	lock["httpPort"] = info.httpPort;
	lock["version"] = armVersion;
	lock["apiVersion"] = apiVersion;
	lock["startedAt"] = iso(info.startedAt);
	auto lockPath = buildPath(dir, "engine.json");
	write(lockPath, lock.toPrettyString() ~ "\n");
	logMsg(dir, "engine started pid " ~ info.pid.to!string ~ " pipe " ~ info.pipe ~ " http " ~ info.httpPort.to!string);

	// Populate initial local snapshot and state.kdl asynchronously right after listeners bind
	auto initThread = new Thread(() {
		state.attachThread();
		try
		{
			state.refreshLocal(false);
			state.recordEvent("status.refreshed");
		}
		catch (Exception e)
			logMsg(dir, "initial refresh: " ~ e.msg);
	});
	initThread.isDaemon = true;
	initThread.start();

	version (Windows)
		SetConsoleCtrlHandler(&consoleHandler, true);

	auto profileId = resolveProfileId(cfg, hostname);
	auto globalPath = resolveGlobalSourcePath(cfg.rulesRepoPath);
	auto overlayPath = buildPath(cfg.rulesRepoPath, "profiles", profileId ~ ".overlay.md");

	Stamp lastRules = stampOf(globalPath);
	Stamp lastOverlay = stampOf(overlayPath);
	Stamp lastComposed = stampOf(cfg.composedPath);
	Stamp lastHarness = stampOf(cfg.harnessMdPath);

	bool ignoreComposedOnce = false;
	bool ignoreRulesOnce = false;
	bool ignoreOverlayOnce = false;

	auto lastSyncAt = Clock.currTime;
	auto lastFetchAt = Clock.currTime;
	auto lastCatalogAt = Clock.currTime;

	while (!atomicLoad(stopRequested))
	{
		Thread.sleep(cfg.debounceMs.msecs);
		try
		{
			auto now = Clock.currTime;
			if ((now - lastSyncAt).total!"seconds" >= cfg.syncIntervalSec)
			{
				// Compare git metadata first. Spawn git only for repos whose stamp changed,
				// or on the slower full inspect inside refreshReposCheap.
				state.refreshReposCheap(true);
				lastSyncAt = now;
			}
			if (cfg.remoteFetchIntervalSec > 0 && (now - lastFetchAt).total!"seconds" >= cfg.remoteFetchIntervalSec)
			{
				// Fetch remote refs without auto-pulling (supply-chain guard gates pulls)
				state.fetchRepos("");
				lastFetchAt = now;
			}
			if (cfg.remoteFetchIntervalSec > 0 && (now - lastCatalogAt).total!"seconds" >= cfg.remoteFetchIntervalSec)
			{
				state.refreshLocal(false);
				lastCatalogAt = now;
			}

			auto h = stampOf(cfg.harnessMdPath);
			if (changed(h, lastHarness))
			{
				lastHarness = h;
				state.refreshLocal(false);
				state.recordEvent("harnesses.updated");
			}

			if (exists(globalPath))
			{
				auto r = stampOf(globalPath);
				if (changed(r, lastRules))
				{
					lastRules = r;
					if (ignoreRulesOnce)
						ignoreRulesOnce = false;
					else if (exists(cfg.composedPath))
					{
						state.setWatchState("recomposing-from-rules", false, "");
						auto res = composeOnce(cfg, hostname);
						lastComposed = stampOf(res.composedPath);
						ignoreComposedOnce = true;
						state.setWatchState("idle", false, "");
					}
				}
			}

			if (exists(overlayPath))
			{
				auto o = stampOf(overlayPath);
				if (changed(o, lastOverlay))
				{
					lastOverlay = o;
					if (ignoreOverlayOnce)
						ignoreOverlayOnce = false;
					else if (exists(cfg.composedPath))
					{
						state.setWatchState("recomposing-from-overlay", false, "");
						auto res = composeOnce(cfg, hostname);
						lastComposed = stampOf(res.composedPath);
						ignoreComposedOnce = true;
						state.setWatchState("idle", false, "");
					}
				}
			}

			if (exists(cfg.composedPath))
			{
				auto c = stampOf(cfg.composedPath);
				if (changed(c, lastComposed))
				{
					lastComposed = c;
					if (ignoreComposedOnce)
						ignoreComposedOnce = false;
					else
					{
						auto text = readText(cfg.composedPath);
						auto sections = parseComposed(text);
						if (!sections.hasMarkers)
						{
							state.setWatchState("error", true, "composed file missing markers");
							continue;
						}
						state.setWatchState("patching-sources", true, "");
						patchGlobalFromComposed(cfg, text);
						patchMachineFromComposed(cfg, hostname, text);
						lastRules = stampOf(globalPath);
						lastOverlay = stampOf(overlayPath);
						ignoreRulesOnce = true;
						ignoreOverlayOnce = true;
						state.setWatchState("idle", false, "");
					}
				}
			}
		}
		catch (Exception e)
		{
			state.setWatchState("error", true, e.msg);
			logMsg(dir, "watch loop error: " ~ e.msg);
		}
	}

	Thread.sleep(150.msecs);
	if (httpApi !is null)
		httpApi.stop();
	try
		remove(lockPath);
	catch (Exception)
	{
	}
	logMsg(dir, "engine stopped");
	return 0;
}
