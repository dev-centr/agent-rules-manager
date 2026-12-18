module tests.main;

import core.memory : GC;
import core.thread : Thread;
import std.file : exists, mkdirRecurse, rmdirRecurse, tempDir, write;
import std.json;
import std.path : buildPath;
import std.stdio : writeln;

import tgc.gcobj;
import tgc.region : Region;

import arm.config : defaultConfig;
import arm.engine.state : EngineState;
import arm.harnesses : parseHarnessMd;
import arm.skills : auditSkillMatrix, linkSkill, loadSkillCatalog, syncHarness;

void main()
{
	writeln("All Agent Rules Manager unit tests passed.");
}

// Stress test tgc shared Region across concurrent worker threads + GC.collect()
unittest
{
	import std.process : environment;

	auto tmp = buildPath(tempDir(), "arm-tgc-stress");
	if (exists(tmp))
		rmdirRecurse(tmp);
	mkdirRecurse(buildPath(tmp, "ws"));
	environment["AGENT_RULES_STATE_DIR"] = buildPath(tmp, "state");
	scope (exit)
	{
		environment.remove("AGENT_RULES_STATE_DIR");
		if (exists(tmp))
			rmdirRecurse(tmp);
	}

	auto cfg = defaultConfig(tmp);
	cfg.agentWorkspaceRoot = buildPath(tmp, "ws");
	cfg.harnessMdPath = buildPath(tmp, "harness.md");
	auto st = new EngineState(cfg, "test-host");
	assert(st.region.valid(), "tgc must be active for unittest configuration");

	Thread[] workers;
	foreach (w; 0 .. 4)
	{
		auto t = new Thread(() {
			st.attachThread();
			foreach (i; 0 .. 20)
			{
				st.recordEvent("test.tick", JSONValue(["worker": JSONValue(w), "iter": JSONValue(i)]));
				if (i == 0)
				{
					st.refreshLocal(false);
					auto snap = st.fullStatusJson(false, false, "");
					assert("repos" in snap);
				}
				GC.collect();
			}
		});
		t.start();
		workers ~= t;
	}
	foreach (t; workers)
		t.join();

	auto evs = st.eventsSince(0, 0);
	assert(evs["seq"].integer == 80);
}

// End-to-end sandboxed skill junction sync + harness.md stamp test
unittest
{
	auto tmp = buildPath(tempDir(), "arm-sync-e2e");
	if (exists(tmp))
		rmdirRecurse(tmp);
	auto repo = buildPath(tmp, "github.com", "dev-centr", "agent-rules");
	auto skillA = buildPath(repo, "skills", "alpha-skill");
	auto skillB = buildPath(repo, "skills", "excluded-skill");
	auto discRoot = buildPath(tmp, "harness-disc");
	mkdirRecurse(skillA);
	mkdirRecurse(skillB);
	mkdirRecurse(discRoot);
	scope (exit)
		if (exists(tmp))
			rmdirRecurse(tmp);

	write(buildPath(repo, "skills", "CATALOG.md"),
		"# Catalog\n| Skill | Triggers | Status | Notes |\n| --- | --- | --- | --- |\n| `alpha-skill` | a | active | ok |\n| `excluded-skill` | b | active | skip |\n");
	write(buildPath(skillA, "SKILL.md"), "---\nname: alpha-skill\ndescription: alpha\n---\n");
	write(buildPath(skillB, "SKILL.md"), "---\nname: excluded-skill\ndescription: beta\n---\n");

	auto hMd = buildPath(tmp, "harness.md");
	write(hMd, "```text\nHARNESS_NAME = test-harness\nSKILLS_DISCOVERY_ROOT = " ~ discRoot ~ "\nSKILLS_EXCLUDED = excluded-skill\nAGENT_RULES_SYNCED_SHA = old\n```\n");

	auto hs = parseHarnessMd(import_read(hMd));
	hs[0].skillsDiscoveryRoot = discRoot;
	auto cat = loadSkillCatalog(tmp, repo);
	assert(cat.length == 2);

	// Dry run must not create links
	auto dry = syncHarness(hs[0], cat, hMd, repo, true, false);
	assert(dry.ok && dry.linked.length == 1 && dry.linked[0] == "alpha-skill");
	assert(!exists(buildPath(discRoot, "alpha-skill")));

	// Real run links alpha-skill, skips excluded-skill
	auto realRun = syncHarness(hs[0], cat, hMd, repo, false, false);
	assert(realRun.ok && realRun.linked.length == 1);
	assert(exists(buildPath(discRoot, "alpha-skill", "SKILL.md")));
	assert(!exists(buildPath(discRoot, "excluded-skill")));
}

private string import_read(string p)
{
	import std.file : readText;
	return readText(p);
}
