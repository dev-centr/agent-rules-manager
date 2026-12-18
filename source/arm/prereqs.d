/// Sync prerequisites and read-only expected-mcps visibility.
module arm.prereqs;

import std.algorithm.searching : canFind, endsWith, startsWith;
import std.array : split;
import std.conv : to;
import std.datetime.systime : Clock, SysTime;
import std.file : exists, isFile, readText;
import std.json;
import std.path : buildPath;
import std.process : environment;
import std.string : indexOf, splitLines, strip, toLower;

import arm.model : normSlashes, runQuiet;

struct PrereqCheck
{
	string id;
	string title;
	string status; // "ok" | "warn" | "missing"
	string detail;
}

struct ExpectedMcpItem
{
	string name;
	string layer; // "user" | "org"
	string status; // "required" | "recommended" | "optional" | "planned"
}

struct PrereqSummary
{
	PrereqCheck[] checks;
	ExpectedMcpItem[] expectedMcps;
}

PrereqSummary inspectPrereqs(string codeRoot, string canonicalRepoPath)
{
	PrereqSummary sum;

	// 1. Encoding guard (`git config --global core.hooksPath`)
	{
		PrereqCheck c;
		c.id = "encoding-guard";
		c.title = "Encoding guard git hook";
		auto r = runQuiet(["git", "config", "--global", "--get", "core.hooksPath"]);
		if (r.status == 0 && r.output.strip.length)
		{
			auto hp = r.output.strip;
			c.status = exists(hp) ? "ok" : "warn";
			c.detail = hp;
		}
		else
		{
			c.status = "missing";
			c.detail = "git config --global core.hooksPath is not configured.";
		}
		sum.checks ~= c;
	}

	// 2. Windows PATH truncation & canonical shim priority check
	{
		PrereqCheck c;
		c.id = "windows-path";
		c.title = "Windows PATH & FreeCLI shim order";
		version (Windows)
		{
			auto reg = readWindowsRegistryPath();
			auto proc = environment.get("PATH", "");
			auto home = environment.get("USERPROFILE", "");
			auto baseShim = home.length ? normSlashes(buildPath(home, ".local", "bin")).toLower : "";
			auto autoShim = home.length ? normSlashes(buildPath(home, ".local", "bin", "auto")).toLower : "";

			int regCount = 0;
			int missingInProc = 0;
			bool[string] procSet;
			foreach (p; proc.split(";"))
			{
				auto norm = normSlashes(p.strip).toLower;
				while (norm.endsWith("/"))
					norm = norm[0 .. $ - 1];
				if (norm.length)
					procSet[norm] = true;
			}
			string[] regList;
			foreach (p; reg.split(";"))
			{
				auto norm = normSlashes(p.strip).toLower;
				while (norm.endsWith("/"))
					norm = norm[0 .. $ - 1];
				if (!norm.length)
					continue;
				regList ~= norm;
				regCount++;
				if (norm !in procSet)
					missingInProc++;
			}
			bool shimOrderOk = regList.length >= 2 && (regList[0] == baseShim || regList[1] == baseShim);
			if (missingInProc > 0)
			{
				c.status = "warn";
				c.detail = "Process PATH dropped " ~ to!string(missingInProc) ~ " registry entries (Explorer 2047-char truncation active).";
			}
			else if (!shimOrderOk && baseShim.length)
			{
				c.status = "warn";
				c.detail = "Registry PATH ok, but ~/.local/bin is not at top priority indices.";
			}
			else
			{
				c.status = "ok";
				c.detail = "0 entries dropped; canonical shim directories prioritized.";
			}
		}
		else
		{
			c.status = "ok";
			c.detail = "POSIX PATH active.";
		}
		sum.checks ~= c;
	}

	// 3. Hive-watch freshness
	{
		PrereqCheck c;
		c.id = "hive-watch";
		c.title = "Hive remotes freshness";
		auto hwPath = buildPath(codeRoot, "hive-watch.status.json");
		if (!exists(hwPath) || !isFile(hwPath))
		{
			c.status = "missing";
			c.detail = "hive-watch.status.json not found under CODE_ROOT.";
		}
		else
		{
			try
			{
				auto j = parseJSON(readText(hwPath));
				string checkedAt = "";
				if (auto p = "checkedAt" in j)
					if (p.type == JSONType.string)
						checkedAt = p.str;
				if (checkedAt.length)
				{
					auto st = SysTime.fromISOExtString(checkedAt);
					auto ageH = (Clock.currTime - st).total!"hours";
					c.status = ageH > 24 ? "warn" : "ok";
					c.detail = "Last checked " ~ to!string(ageH) ~ "h ago (" ~ checkedAt ~ ")";
				}
				else
				{
					c.status = "warn";
					c.detail = "checkedAt missing in hive-watch.status.json.";
				}
			}
			catch (Exception e)
			{
				c.status = "warn";
				c.detail = "Failed to parse hive-watch.status.json: " ~ e.msg;
			}
		}
		sum.checks ~= c;
	}

	// 4. Read-only expected-mcps.kdl manifests
	if (canonicalRepoPath.length)
	{
		sum.expectedMcps ~= parseExpectedMcpsKdl(buildPath(canonicalRepoPath, "catalogs", "expected-mcps.kdl"), "user");
		sum.expectedMcps ~= parseExpectedMcpsKdl(buildPath(canonicalRepoPath, "agents", "expected-mcps.kdl"), "org");
	}

	return sum;
}

version (Windows)
private string readWindowsRegistryPath()
{
	import core.sys.windows.winbase : ExpandEnvironmentStringsW;
	import std.utf : toUTF16z, toUTF8;
	import std.windows.registry : Registry;

	string expandEnv(string raw)
	{
		if (!raw.length)
			return "";
		wchar[8192] buf;
		auto n = ExpandEnvironmentStringsW(raw.toUTF16z, buf.ptr, cast(uint) buf.length);
		if (n > 0 && n <= buf.length)
			return toUTF8(buf[0 .. n - 1]);
		return raw;
	}

	string combine;
	foreach (pair; [
		["HKLM", `SYSTEM\CurrentControlSet\Control\Session Manager\Environment`],
		["HKCU", `Environment`]
	])
	{
		try
		{
			auto root = pair[0] == "HKLM" ? Registry.localMachine : Registry.currentUser;
			auto k = root.getKey(pair[1]);
			auto v = expandEnv(k.getValue("Path").value_SZ);
			if (v.length)
				combine = combine.length ? (combine ~ ";" ~ v) : v;
		}
		catch (Exception)
		{
		}
	}
	return combine;
}

private ExpectedMcpItem[] parseExpectedMcpsKdl(string path, string layer)
{
	ExpectedMcpItem[] items;
	if (!exists(path) || !isFile(path))
		return items;
	try
	{
		foreach (raw; readText(path).splitLines())
		{
			auto line = raw.strip;
			if (!line.length || line.startsWith("//") || line.startsWith("#"))
				continue;
			if (!line.startsWith("server "))
				continue;
			auto q1 = line.indexOf('"');
			if (q1 < 0)
				continue;
			auto q2 = line[q1 + 1 .. $].indexOf('"');
			if (q2 <= 0)
				continue;
			auto name = line[q1 + 1 .. q1 + 1 + q2];
			string status = "required";
			auto stIdx = line.indexOf("status=");
			if (stIdx >= 0)
			{
				auto rest = line[stIdx + 7 .. $].strip;
				if (rest.startsWith("\""))
				{
					auto sq2 = rest[1 .. $].indexOf('"');
					if (sq2 > 0)
						status = rest[1 .. 1 + sq2];
				}
			}
			items ~= ExpectedMcpItem(name, layer, status);
		}
	}
	catch (Exception)
	{
	}
	return items;
}

JSONValue prereqsToJson(const PrereqSummary sum)
{
	JSONValue[] ch;
	foreach (c; sum.checks)
	{
		ch ~= JSONValue([
			"id": JSONValue(c.id),
			"title": JSONValue(c.title),
			"status": JSONValue(c.status),
			"detail": JSONValue(c.detail),
		]);
	}
	JSONValue[] mcps;
	foreach (m; sum.expectedMcps)
	{
		mcps ~= JSONValue([
			"name": JSONValue(m.name),
			"layer": JSONValue(m.layer),
			"status": JSONValue(m.status),
		]);
	}
	return JSONValue([
		"checks": JSONValue(ch),
		"expectedMcps": JSONValue(mcps),
	]);
}
