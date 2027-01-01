/// Thread-safe engine state owner backed by a tgc shared Region.
///
/// Cross-thread snapshots are stored exclusively as flat region-allocated immutable
/// JSON strings so no thread ever retains a pointer to another thread's private tgc heap.
module arm.engine.state;

import core.sync.condition : Condition;
import core.sync.mutex : Mutex;
import core.time : msecs;
import std.algorithm.searching : canFind;
import std.json;
import std.string : toLower;

import tgc.region : Region;

import arm.compose : composeOnce, composeResultToJson;
import arm.config : configToJson, defaultConfig, detectHostname, RulesConfig, saveConfig;
import arm.guard : GuardReport, guardReportToJson, inspectIncoming;
import arm.harnesses : HarnessEntry, harnessesToJson, harnessToJson, loadHarnesses;
import arm.layers : layersToJson, resolveRuleLayers;
import arm.model : ErrCode, getBool, getLong, getStr, isoNow, normSlashes, RpcError;
import arm.prereqs : inspectPrereqs, prereqsToJson;
import std.datetime.systime : Clock, SysTime;

import arm.repos : DiscoveredRepo, discoverRulesRepos, fetchAndInspectRepo, guardedPullRepo,
	inspectRepo, pushRepo, repoGitStamp, reposToJson, reposToLegacyJson, repoStatusToJson, RepoStatus,
	stateFilePath, writeStateFile;
import arm.skills : auditMatrixToJson, auditSkillMatrix, loadSkillCatalog,
	skillCatalogToJson, syncHarness, syncResultToJson;
import arm.workspace : cleanScratchOlderThan, inspectWorkspace, scratchCleanToJson, workspaceToJson;

struct EventItem
{
	long seq;
	string jsonLine;
}

final class EngineState
{
	Region region;
	private Mutex mtx;
	private Mutex refreshMtx;
	private Condition evCond;

	private string hostname_;
	private string cachedConfigJson_;
	private string cachedReposJson_ = "[]";
	private string cachedLegacyReposJson_ = "[]";
	private string cachedHarnessesJson_ = "[]";
	private string cachedSkillsJson_ = "[]";
	private string cachedMatrixJson_ = "[]";
	private string cachedWorkspaceJson_ = "{}";
	private string cachedPrereqsJson_ = "{}";
	private string cachedRepoKey_;
	private string[string] repoStampByPath_;
	private RepoStatus[string] repoCacheByPath_;
	private SysTime lastFullInspectAt_;
	private bool haveFullInspect_;

	private string watchStatus_ = "idle";
	private string lastError_ = "";
	private bool dirty_;
	private string lastRefreshAt_ = "";

	private long seq_;
	private EventItem[] events_;

	this(const RulesConfig cfg, string hostname)
	{
		region = Region.create();
		region.attach();
		mtx = new Mutex();
		refreshMtx = new Mutex();
		evCond = new Condition(mtx);
		auto _scope = region.enter();
		this.hostname_ = hostname.idup;
		this.cachedConfigJson_ = configToJson(cfg).toString().idup;
	}

	void attachThread()
	{
		region.attach();
	}

	string hostname()
	{
		synchronized (mtx)
			return hostname_;
	}

	RulesConfig readConfig()
	{
		string raw;
		synchronized (mtx)
			raw = cachedConfigJson_;
		return configFromJsonString(raw);
	}

	JSONValue configJson()
	{
		string raw;
		synchronized (mtx)
			raw = cachedConfigJson_;
		return parseJSON(raw);
	}

	private static RulesConfig configFromJsonString(string raw)
	{
		auto j = parseJSON(raw);
		auto cr = getStr(j, "codeRoot");
		RulesConfig c = defaultConfig(cr);
		auto cp = getStr(j, "configPath");
		if (cp.length) c.configPath = cp;
		auto rr = getStr(j, "rulesRepoPath");
		if (rr.length) c.rulesRepoPath = rr;
		auto comp = getStr(j, "composedPath");
		if (comp.length) c.composedPath = comp;
		auto ap = getStr(j, "activeProfile");
		if (ap.length) c.activeProfile = ap;
		auto hm = getStr(j, "harnessMdPath");
		if (hm.length) c.harnessMdPath = hm;
		auto aw = getStr(j, "agentWorkspaceRoot");
		if (aw.length) c.agentWorkspaceRoot = aw;
		c.debounceMs = cast(uint) getLong(j, "debounceMs", 500);
		c.ipcPort = cast(ushort) getLong(j, "ipcPort", 17355);
		c.autoPush = getBool(j, "autoPush", true);
		c.syncIntervalSec = cast(uint) getLong(j, "syncIntervalSec", 60);
		c.remoteFetchIntervalSec = cast(uint) getLong(j, "remoteFetchIntervalSec", 300);
		if ("syncRepos" in j && j["syncRepos"].type == JSONType.array)
		{
			foreach (item; j["syncRepos"].array)
				if (item.type == JSONType.string && item.str.length)
					c.syncRepos ~= item.str;
		}
		if ("hostnameMap" in j && j["hostnameMap"].type == JSONType.object)
		{
			foreach (string k, ref v; j["hostnameMap"].object)
				if (v.type == JSONType.string)
					c.hostnameMap[k] = v.str;
		}
		return c;
	}

	void recordEvent(string type, JSONValue data = JSONValue.emptyObject)
	{
		region.attach();
		synchronized (mtx)
		{
			auto _scope = region.enter();
			seq_++;
			JSONValue ev = JSONValue.emptyObject;
			ev["seq"] = seq_;
			ev["type"] = type.idup;
			ev["at"] = isoNow().idup;
			ev["data"] = data;
			events_ ~= EventItem(seq_, ev.toString().idup);
			if (events_.length > 256)
				events_ = events_[$ - 256 .. $].dup;
			evCond.notifyAll();
		}
	}

	long currentSeq()
	{
		synchronized (mtx)
			return seq_;
	}

	JSONValue eventsSince(long since, long waitMs)
	{
		region.attach();
		synchronized (mtx)
		{
			if (waitMs > 0 && seq_ <= since)
				evCond.wait(waitMs.msecs);
			JSONValue[] arr;
			foreach (e; events_)
			{
				if (e.seq > since)
					arr ~= parseJSON(e.jsonLine);
			}
			JSONValue r = JSONValue.emptyObject;
			r["seq"] = seq_;
			r["events"] = JSONValue(arr);
			return r;
		}
	}

	void setWatchState(string status, bool dirty, string lastError)
	{
		region.attach();
		synchronized (mtx)
		{
			auto _scope = region.enter();
			watchStatus_ = status.idup;
			dirty_ = dirty;
			lastError_ = lastError.idup;
		}
	}

	string watchStatus()
	{
		synchronized (mtx)
			return watchStatus_;
	}

	bool isDirty()
	{
		synchronized (mtx)
			return dirty_;
	}

	string lastError()
	{
		synchronized (mtx)
			return lastError_;
	}

	private void readPreviousTimes(out string[string] prevFetchByPath, out string[string] prevPushByPath)
	{
		string raw;
		synchronized (mtx)
			raw = cachedReposJson_;
		try
		{
			auto arr = parseJSON(raw);
			if (arr.type == JSONType.array)
			{
				foreach (item; arr.array)
				{
					auto p = getStr(item, "path");
					if (!p.length) continue;
					auto lf = getStr(item, "lastFetchAt");
					auto lp = getStr(item, "lastPushAt");
					if (lf.length) prevFetchByPath[p] = lf;
					if (lp.length) prevPushByPath[p] = lp;
				}
			}
		}
		catch (Exception)
		{
		}
	}

	void refreshLocalIfEmpty()
	{
		synchronized (mtx)
			if (lastRefreshAt_.length > 0)
				return;
		synchronized (refreshMtx)
		{
			synchronized (mtx)
				if (lastRefreshAt_.length > 0)
					return;
			refreshLocal(false);
		}
	}

	void refreshLocal(bool allowAutoPush = false)
	{
		refreshSnapshot(allowAutoPush, true, true);
	}

	/// Background tick. Reuses the last inspect when git metadata is unchanged,
	/// and leaves the skill, harness, and workspace catalog alone.
	void refreshReposCheap(bool allowAutoPush = false)
	{
		refreshSnapshot(allowAutoPush, false, false);
	}

	private void refreshSnapshot(bool allowAutoPush, bool refreshCatalog, bool forceInspect)
	{
		region.attach();
		bool changedRepos = false;
		synchronized (refreshMtx)
		{
			auto snapCfg = readConfig();
		string[string] prevFetch;
		string[string] prevPush;
		readPreviousTimes(prevFetch, prevPush);

		auto discovered = discoverRulesRepos(snapCfg);
		auto now = Clock.currTime;
		bool staleFull = !haveFullInspect_ || (now - lastFullInspectAt_).total!"seconds" >= 300;
		bool inspectAll = forceInspect || refreshCatalog || staleFull;
		RepoStatus[] nextRepos;
		string[string] nextStamps;
		RepoStatus[string] nextCache;
		foreach (d; discovered)
		{
			auto pf = (d.path in prevFetch) ? prevFetch[d.path] : "";
			auto pp = (d.path in prevPush) ? prevPush[d.path] : "";
			auto stamp = repoGitStamp(d.path);
			RepoStatus st;
			if (!inspectAll && stamp.length && (d.path in repoStampByPath_) && repoStampByPath_[d.path] == stamp
				&& (d.path in repoCacheByPath_))
			{
				st = repoCacheByPath_[d.path];
				if (pf.length)
					st.lastFetchAt = pf;
				if (pp.length)
					st.lastPushAt = pp;
			}
			else
			{
				st = inspectRepo(d.path, d.role, allowAutoPush && snapCfg.autoPush, pf, pp);
				stamp = repoGitStamp(d.path);
			}
			nextRepos ~= st;
			nextStamps[d.path] = stamp;
			nextCache[d.path] = st;
		}
		repoStampByPath_ = nextStamps;
		repoCacheByPath_ = nextCache;
		if (inspectAll)
		{
			lastFullInspectAt_ = now;
			haveFullInspect_ = true;
		}
		writeStateFile(snapCfg, nextRepos);

		string harnessesJsonStr;
		string skillsJsonStr;
		string matrixJsonStr;
		string wsJsonStr;
		string prereqJsonStr;
		if (refreshCatalog || !cachedHarnessesJson_.length || cachedHarnessesJson_ == "[]")
		{
			auto nextHarnesses = loadHarnesses(snapCfg.harnessMdPath, snapCfg.codeRoot, snapCfg.rulesRepoPath);
			auto nextSkills = loadSkillCatalog(snapCfg.codeRoot, snapCfg.rulesRepoPath);
			auto nextMatrix = auditSkillMatrix(nextSkills, nextHarnesses);
			auto nextWorkspace = inspectWorkspace(snapCfg.agentWorkspaceRoot);
			auto nextPrereqs = inspectPrereqs(snapCfg.codeRoot, snapCfg.rulesRepoPath);
			harnessesJsonStr = harnessesToJson(nextHarnesses).toString();
			skillsJsonStr = skillCatalogToJson(nextSkills).toString();
			matrixJsonStr = auditMatrixToJson(nextMatrix).toString();
			wsJsonStr = workspaceToJson(nextWorkspace).toString();
			prereqJsonStr = prereqsToJson(nextPrereqs).toString();
		}
		else
		{
			synchronized (mtx)
			{
				harnessesJsonStr = cachedHarnessesJson_;
				skillsJsonStr = cachedSkillsJson_;
				matrixJsonStr = cachedMatrixJson_;
				wsJsonStr = cachedWorkspaceJson_;
				prereqJsonStr = cachedPrereqsJson_;
			}
		}

		auto reposJsonStr = reposToJson(nextRepos).toString();
		auto legacyJsonStr = reposToLegacyJson(nextRepos).toString();
		auto nowStr = isoNow();

		string nextKey;
		foreach (nr; nextRepos)
			nextKey ~= nr.path ~ ":" ~ nr.head ~ ":" ~ nr.state ~ ";";

		synchronized (mtx)
		{
			auto _scope = region.enter();
			if (cachedRepoKey_ != nextKey)
				changedRepos = true;
			cachedRepoKey_ = nextKey.idup;
			cachedReposJson_ = reposJsonStr.idup;
			cachedLegacyReposJson_ = legacyJsonStr.idup;
			cachedHarnessesJson_ = harnessesJsonStr.idup;
			cachedSkillsJson_ = skillsJsonStr.idup;
			cachedMatrixJson_ = matrixJsonStr.idup;
			cachedWorkspaceJson_ = wsJsonStr.idup;
			cachedPrereqsJson_ = prereqJsonStr.idup;
			lastRefreshAt_ = nowStr.idup;
			evCond.notifyAll();
		}
		}
		if (changedRepos)
			recordEvent("repos.updated");
	}

	RepoStatus[] fetchRepos(string repoFilter = "")
	{
		region.attach();
		auto snapCfg = readConfig();
		string[string] prevFetch;
		string[string] prevPush;
		readPreviousTimes(prevFetch, prevPush);

		auto discovered = discoverRulesRepos(snapCfg);
		RepoStatus[] fetched;
		RepoStatus[] allNext;
		foreach (d; discovered)
		{
			auto pp = (d.path in prevPush) ? prevPush[d.path] : "";
			if (!repoFilter.length || matchesRepo(d.path, repoFilter))
			{
				auto st = fetchAndInspectRepo(d.path, d.role, pp);
				fetched ~= st;
				allNext ~= st;
			}
			else
			{
				auto pf = (d.path in prevFetch) ? prevFetch[d.path] : "";
				allNext ~= inspectRepo(d.path, d.role, false, pf, pp);
			}
		}
		if (repoFilter.length && fetched.length == 0)
			throw new RpcError(ErrCode.notFound, "unknown rules repository: " ~ repoFilter);

		writeStateFile(snapCfg, allNext);
		auto reposJsonStr = reposToJson(allNext).toString();
		auto legacyJsonStr = reposToLegacyJson(allNext).toString();
		auto nowStr = isoNow();
		string nextKey;
		foreach (nr; allNext)
			nextKey ~= nr.path ~ ":" ~ nr.head ~ ":" ~ nr.state ~ ";";

		synchronized (mtx)
		{
			auto _scope = region.enter();
			cachedRepoKey_ = nextKey.idup;
			cachedReposJson_ = reposJsonStr.idup;
			cachedLegacyReposJson_ = legacyJsonStr.idup;
			lastRefreshAt_ = nowStr.idup;
		}
		recordEvent("repos.fetched");
		return fetched;
	}

	private static bool matchesRepo(string path, string filter)
	{
		auto lowP = normSlashes(path).toLower;
		auto lowF = normSlashes(filter).toLower;
		return lowP == lowF || lowP.canFind(lowF);
	}

	private DiscoveredRepo findRepo(string repoRef)
	{
		auto snapCfg = readConfig();
		foreach (d; discoverRulesRepos(snapCfg))
		{
			if (matchesRepo(d.path, repoRef))
				return d;
		}
		throw new RpcError(ErrCode.notFound, "unknown rules repository: " ~ repoRef);
	}

	GuardReport guardRepo(string repoRef)
	{
		auto d = findRepo(repoRef);
		return inspectIncoming(d.path, d.role, "HEAD", "@{u}");
	}

	JSONValue pullRepo(string repoRef, bool allowOverride)
	{
		auto d = findRepo(repoRef);
		auto pr = guardedPullRepo(d.path, d.role, allowOverride);
		refreshLocal(false);
		recordEvent(pr.blocked ? "repos.pull_blocked" : "repos.pulled", JSONValue(["repo": JSONValue(pr.repo.name)]));
		return JSONValue([
			"ok": JSONValue(pr.ok),
			"blocked": JSONValue(pr.blocked),
			"message": JSONValue(pr.message),
			"repo": repoStatusToJson(pr.repo),
			"guard": guardReportToJson(pr.guard),
		]);
	}

	JSONValue pushRepoAction(string repoRef)
	{
		auto d = findRepo(repoRef);
		auto st = pushRepo(d.path, d.role);
		refreshLocal(false);
		recordEvent("repos.pushed", JSONValue(["repo": JSONValue(st.name)]));
		return JSONValue([
			"ok": JSONValue(st.lastError.length == 0),
			"repo": repoStatusToJson(st),
		]);
	}

	JSONValue fullStatusJson(bool refresh = false, bool doFetch = false, string projectRepo = "")
	{
		if (doFetch)
			fetchRepos("");
		if (refresh)
			refreshLocal(false);
		else
			refreshLocalIfEmpty();

		string cfgStr, repStr, harStr, skStr, matStr, wsStr, prStr;
		string host, ws, le, lra;
		bool dr;
		long sq;

		synchronized (mtx)
		{
			cfgStr = cachedConfigJson_;
			repStr = cachedReposJson_;
			harStr = cachedHarnessesJson_;
			skStr = cachedSkillsJson_;
			matStr = cachedMatrixJson_;
			wsStr = cachedWorkspaceJson_;
			prStr = cachedPrereqsJson_;
			host = hostname_;
			ws = watchStatus_;
			dr = dirty_;
			le = lastError_;
			lra = lastRefreshAt_;
			sq = seq_;
		}

		auto snapCfg = configFromJsonString(cfgStr);
		auto layers = resolveRuleLayers(snapCfg.codeRoot, projectRepo, snapCfg.rulesRepoPath);
		return JSONValue([
			"seq": JSONValue(sq),
			"hostname": JSONValue(host),
			"lastRefreshAt": JSONValue(lra),
			"watchStatus": JSONValue(ws),
			"dirty": JSONValue(dr),
			"lastError": JSONValue(le),
			"stateFilePath": JSONValue(stateFilePath()),
			"config": parseJSON(cfgStr),
			"repos": parseJSON(repStr),
			"harnesses": parseJSON(harStr),
			"skills": parseJSON(skStr),
			"matrix": parseJSON(matStr),
			"layers": layersToJson(layers),
			"workspace": parseJSON(wsStr),
			"prereqs": parseJSON(prStr),
		]);
	}

	JSONValue reposListJson(bool refresh = false)
	{
		if (refresh)
			refreshLocal(false);
		else
			refreshLocalIfEmpty();
		string raw;
		synchronized (mtx)
			raw = cachedReposJson_;
		return parseJSON(raw);
	}

	JSONValue reposLegacyJson()
	{
		string raw;
		synchronized (mtx)
			raw = cachedLegacyReposJson_;
		return parseJSON(raw);
	}

	JSONValue harnessesListJson(bool refresh = false)
	{
		if (refresh)
			refreshLocal(false);
		else
			refreshLocalIfEmpty();
		string raw;
		synchronized (mtx)
			raw = cachedHarnessesJson_;
		return parseJSON(raw);
	}

	JSONValue harnessShowJson(string name)
	{
		auto snapCfg = readConfig();
		auto hs = loadHarnesses(snapCfg.harnessMdPath, snapCfg.codeRoot, snapCfg.rulesRepoPath);
		auto cats = loadSkillCatalog(snapCfg.codeRoot, snapCfg.rulesRepoPath);
		auto mat = auditSkillMatrix(cats, hs);

		HarnessEntry found;
		bool ok = false;
		foreach (h; hs)
		{
			if (h.name.toLower == name.toLower)
			{
				found = h;
				ok = true;
				break;
			}
		}
		if (!ok)
			throw new RpcError(ErrCode.notFound, "unknown harness: " ~ name);

		JSONValue[] skillRows;
		foreach (row; mat)
		{
			if (row.harness.toLower == found.name.toLower)
			{
				skillRows ~= JSONValue([
					"skill": JSONValue(row.skill),
					"state": JSONValue(row.state),
					"installedPath": JSONValue(row.installedPath),
					"actualTarget": JSONValue(row.actualTarget),
					"expectedTarget": JSONValue(row.expectedTarget),
				]);
			}
		}
		auto obj = harnessToJson(found);
		obj["skills"] = JSONValue(skillRows);
		return obj;
	}

	JSONValue syncHarnessesAction(string harnessName, bool allHarnesses, bool doFetch, bool doPush, bool dryRun, bool force)
	{
		if (doFetch)
			fetchRepos("");
		auto snapCfg = readConfig();
		auto hs = loadHarnesses(snapCfg.harnessMdPath, snapCfg.codeRoot, snapCfg.rulesRepoPath);
		auto cats = loadSkillCatalog(snapCfg.codeRoot, snapCfg.rulesRepoPath);

		JSONValue[] results;
		bool matched = false;
		foreach (h; hs)
		{
			if (!allHarnesses && harnessName.length && h.name.toLower != harnessName.toLower)
				continue;
			if (allHarnesses && !h.configuredInHarnessMd && !h.skillsDiscoveryRootExists)
				continue;
			matched = true;
			auto res = syncHarness(h, cats, snapCfg.harnessMdPath, snapCfg.rulesRepoPath, dryRun, force);
			results ~= syncResultToJson(res);
		}
		if (!matched && harnessName.length)
			throw new RpcError(ErrCode.notFound, "unknown harness: " ~ harnessName);

		if (doPush && !dryRun)
			refreshLocal(true);
		else if (!dryRun)
			refreshLocal(false);
		recordEvent("harnesses.synced", JSONValue(["harness": JSONValue(harnessName.length ? harnessName : "all")]));
		return JSONValue(["results": JSONValue(results)]);
	}

	JSONValue skillsMatrixJson(bool refresh = false)
	{
		if (refresh)
			refreshLocal(false);
		else
			refreshLocalIfEmpty();
		string skStr, harStr, matStr;
		synchronized (mtx)
		{
			skStr = cachedSkillsJson_;
			harStr = cachedHarnessesJson_;
			matStr = cachedMatrixJson_;
		}
		return JSONValue([
			"skills": parseJSON(skStr),
			"harnesses": parseJSON(harStr),
			"matrix": parseJSON(matStr),
		]);
	}

	JSONValue layersJson(string repoPath, string readId)
	{
		auto snapCfg = readConfig();
		auto ls = resolveRuleLayers(snapCfg.codeRoot, repoPath, snapCfg.rulesRepoPath);
		JSONValue res = JSONValue(["layers": layersToJson(ls)]);
		if (readId.length)
		{
			import arm.layers : readLayerFile;

			foreach (l; ls)
			{
				if (l.id == readId)
				{
					res["content"] = JSONValue(l.present ? readLayerFile(l.path) : "");
					break;
				}
			}
		}
		return res;
	}

	JSONValue workspaceJson(bool refresh = false)
	{
		if (refresh)
			refreshLocal(false);
		else
			refreshLocalIfEmpty();
		string raw;
		synchronized (mtx)
			raw = cachedWorkspaceJson_;
		return parseJSON(raw);
	}

	JSONValue cleanScratchAction(int olderThanDays, bool dryRun)
	{
		auto snapCfg = readConfig();
		auto res = cleanScratchOlderThan(snapCfg.agentWorkspaceRoot, olderThanDays, dryRun);
		if (!dryRun)
		{
			refreshLocal(false);
			recordEvent("workspace.cleaned");
		}
		return scratchCleanToJson(res);
	}

	JSONValue composeAction()
	{
		auto snapCfg = readConfig();
		auto res = composeOnce(snapCfg, hostname());
		setWatchState("idle", false, "");
		recordEvent("compose.completed");
		return composeResultToJson(res);
	}

	JSONValue updateConfigAction(const JSONValue patch)
	{
		region.attach();
		auto snapCfg = readConfig();
		if (patch.type == JSONType.object)
		{
			if (auto p = "autoPush" in patch.object)
				snapCfg.autoPush = p.type == JSONType.true_;
			if (auto p = "syncIntervalSec" in patch.object)
				if (p.type == JSONType.integer && p.integer >= 5)
					snapCfg.syncIntervalSec = cast(uint) p.integer;
			if (auto p = "remoteFetchIntervalSec" in patch.object)
				if (p.type == JSONType.integer && p.integer >= 0)
					snapCfg.remoteFetchIntervalSec = cast(uint) p.integer;
		}
		saveConfig(snapCfg.configPath, snapCfg);
		auto cfgJsonStr = configToJson(snapCfg).toString();
		synchronized (mtx)
		{
			auto _scope = region.enter();
			cachedConfigJson_ = cfgJsonStr.idup;
		}
		refreshLocal(false);
		recordEvent("config.updated");
		return parseJSON(cfgJsonStr);
	}
}
