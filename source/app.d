module app;

import std.stdio : stderr;

import prohelp.config : InterceptConfig, loadCommand;
import prohelp.intercept : interceptHelp;
import tgc.gcobj;
import dui.cli_launch : CliLaunchSpec;
import dui.window.cli_launch_window : runCliWithLaunchWindow, runServiceWithLaunchWindow;

import arm.cli : run, UsageException;
import arm.client : ArmError, armVersion, EngineUnavailable;
import arm.helppath : isHelpTrigger, rewriteHelpArgs;

private immutable string embeddedHelpKdl = import("help.kdl");

int main(string[] args)
{
	CliLaunchSpec spec;
	spec.toolName = "Agent Rules";
	bool serving = args.length >= 2 && (args[1] == "serve" || args[1] == "--serve" || args[1] == "listen");
	if (serving)
		return runServiceWithLaunchWindow(spec, () => runAgentRulesCli(args));
	return runCliWithLaunchWindow(spec, () => runAgentRulesCli(args));
}

int runAgentRulesCli(string[] args)
{
	auto helpCfg = InterceptConfig.fromContent(embeddedHelpKdl, "help.kdl").withVersion(armVersion);

	// Preserve legacy rulesd --serve / --compose / --write-config / --debug-dump / --version flags
	bool isLegacyFlag = args.length >= 2 && (
		args[1] == "--serve" || args[1] == "--compose" || args[1] == "--write-config"
		|| args[1] == "--debug-dump" || args[1] == "--version" || args[1] == "-V"
		|| args[1] == "--config" || args[1] == "--code-root"
	);

	if (!isLegacyFlag)
	{
		string[] own = args.dup;
		if (own.length >= 3 && isHelpTrigger(own[1]))
		{
			try
				own = rewriteHelpArgs(loadCommand(helpCfg), own);
			catch (Exception)
			{
			}
		}
		auto helpRes = interceptHelp(own, helpCfg);
		if (helpRes.consumed)
			return helpRes.exitCode;
	}

	try
		return run(args);
	catch (UsageException e)
	{
		stderr.writeln("agent-rules: ", e.msg);
		return 2;
	}
	catch (ArmError e)
	{
		stderr.writeln("agent-rules: ", e.msg);
		return 1;
	}
	catch (EngineUnavailable e)
	{
		stderr.writeln("agent-rules: ", e.msg);
		return 3;
	}
	catch (Exception e)
	{
		stderr.writeln("agent-rules: ", e.msg);
		return 1;
	}
}
