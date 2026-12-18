/// Map `agent-rules help <command>` onto `commands <topic>` in help.kdl.
module arm.helppath;

import std.algorithm.searching : startsWith;
import std.string : toLower;

import prohelp.parser : Command;

immutable string[2][] commandSections = [
	["version", "version"],
	["status", "status"],
	["repos", "repos"],
	["layers", "layers"],
	["harnesses", "harnesses"],
	["skills", "skills"],
	["sync", "sync"],
	["workspace", "workspace"],
	["compose", "compose"],
	["bootstrap", "bootstrap"],
	["install-prompt", "install-prompt"],
	["mount", "mount"],
	["unmount", "unmount"],
	["mount-status", "mount-status"],
	["bundle", "bundle"],
	["read", "read"],
	["engine", "engine"],
	["serve", "engine"],
	["mcp", "mcp"],
];

private immutable string[] helpTriggers = ["help", "-help", "--help", "-h"];

bool isHelpTrigger(string arg)
{
	auto t = arg.toLower;
	foreach (h; helpTriggers)
		if (t == h || ((h == "help" || h == "-help") && t.startsWith(h ~ "/")))
			return true;
	return false;
}

string[] resolveHelpPath(Command cmd, string[] path)
{
	if (path.length == 0)
		return path;
	auto head = path[0].toLower;
	foreach (pair; commandSections)
		if (pair[0] == head && cmd.findSection(["commands", pair[1]]) !is null)
			return ["commands", pair[1]] ~ path[1 .. $];
	if (cmd.findSection(path) !is null)
		return path;
	return path;
}

string[] rewriteHelpArgs(Command cmd, string[] own)
{
	if (own.length < 3 || !isHelpTrigger(own[1]))
		return own;
	string[] rest;
	foreach (a; own[2 .. $])
		if (a != "*" && a != "all")
			rest ~= a;
	string[] marks;
	foreach (a; own[2 .. $])
		if (a == "*" || a == "all")
			marks ~= a;
	return own[0 .. 2] ~ resolveHelpPath(cmd, rest) ~ marks;
}

unittest
{
	import prohelp.config : InterceptConfig, loadCommand;

	auto cmd = loadCommand(InterceptConfig.fromContent(import("help.kdl"), "help.kdl"));
	foreach (pair; commandSections)
	{
		auto path = resolveHelpPath(cmd, [pair[0]]);
		assert(cmd.findSection(path) !is null, "no help for command " ~ pair[0]);
	}
	assert(rewriteHelpArgs(cmd, ["agent-rules", "help", "sync"]) == ["agent-rules", "help", "commands", "sync"]);
	assert(!isHelpTrigger("?"));
}
