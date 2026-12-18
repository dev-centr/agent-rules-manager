/// 9-layer rules model and referenced-page tree resolver.
module arm.layers;

import std.algorithm.searching : endsWith, startsWith;
import std.array : replace;
import std.file : exists, isFile, readText;
import std.json;
import std.path : buildNormalizedPath, buildPath, dirName, pathSplitter, relativePath;
import std.process : environment;
import std.string : indexOf;

struct RulePage
{
	string label;
	string path;
	RulePage[] children;
}

struct RuleLayer
{
	string id;
	string title;
	string place;
	string detail;
	string path;
	bool present;
	RulePage[] pages;
}

RuleLayer[] resolveRuleLayers(string codeRoot, string repoPath = "", string canonicalRulesPath = "")
{
	auto place = locateRepo(codeRoot, repoPath);
	auto codeCanonical = codeRoot.length ? buildPath(codeRoot, "github.com", "dev-centr", "agent-rules") : "";
	string rulesRoot = (codeCanonical.length && exists(codeCanonical))
		? codeCanonical
		: (canonicalRulesPath.length ? canonicalRulesPath : codeCanonical);
	string portable = buildPath(rulesRoot, "user.md");
	if (!exists(portable))
	{
		auto legacy = buildPath(rulesRoot, "RULES.md");
		if (exists(legacy))
			portable = legacy;
	}
	string house = buildPath(rulesRoot, "general", "creator.md");
	string catalog = buildPath(rulesRoot, "skills", "CATALOG.md");

	string orgPath;
	bool adopted;
	if (place.owner.length && place.host.length)
	{
		orgPath = buildPath(codeRoot, place.host, place.owner, "agent-rules", "AGENTS.md");
		adopted = fileContains(orgPath, "house format default");
	}
	else
	{
		// Default to dev-centr org wrapper when no repo is selected so Org row is inspectable.
		auto devCentrOrg = buildPath(codeRoot, "github.com", "dev-centr", "agent-rules", "AGENTS.md");
		if (exists(devCentrOrg))
		{
			orgPath = devCentrOrg;
			adopted = fileContains(orgPath, "house format default");
		}
	}

	string projectPath = repoPath.length ? buildPath(repoPath, "AGENTS.md") : "";
	string personal = personalRulesPath(codeRoot, portable);
	string product = buildPath(codeRoot, "github.com", "dev-centr", "devcentr-agent-rules", "AGENTS.md");

	RuleLayer[] layers;
	layers ~= fileLayer("portable", "Portable",
		"Stack 1 of 3. Applied first. Baseline across teams and harnesses.",
		"user.md plus general/*. Everyone using the template gets this baseline.",
		portable);
	layers ~= fileLayer("org", "Org",
		"Stack 2 of 3. Wins over Portable where they disagree.",
		place.owner.length
			? "Overlay for " ~ place.owner ~ ". One org; satellites keep thin pointers."
			: "Showing dev-centr org overlay. Pick a repo to inspect another org.",
		orgPath);
	layers ~= fileLayer("project", "Project",
		"Stack 3 of 3. Adds facts about one repository. Does not override Org.",
		repoPath.length
			? "AGENTS.md in the selected repository."
			: "Select a repository to inspect its AGENTS.md.",
		projectPath);
	layers ~= fileLayer("house", "House",
		"Conditional section inside Portable, active when the org adopts it.",
		adopted
			? "This org's overlay adopts the house format default."
			: (orgPath.length
				? "This org's overlay does not adopt the house format default."
				: "Select a repository to see whether its org adopts the house section."),
		house);
	layers ~= fileLayer("personal", "Personal",
		"Fork deltas for one person (never overrides Org policy).",
		personal.length
			? "Personal agent-rules user.md / RULES.md."
			: "No separate personal user.md found.",
		personal);
	layers ~= fileLayer("machine", "Machine",
		"Workstation facts (never committed).",
		"machine.md at the code hive root.",
		buildPath(codeRoot, "machine.md"));
	layers ~= fileLayer("harness", "Harness",
		"Per-harness runtime config & sync stamps (never committed).",
		"harness.md at the code hive root.",
		buildPath(codeRoot, "harness.md"));
	layers ~= fileLayer("product", "Product",
		"Used when a product app acts on the user's behalf.",
		"devcentr-agent-rules AGENTS.md when present.",
		product);
	layers ~= fileLayer("skills", "Skills",
		"On-demand curricula loaded by task trigger.",
		"skills/CATALOG.md inventory.",
		catalog);

	attachNestedPages(layers);
	return layers;
}

void attachNestedPages(ref RuleLayer[] layers)
{
	string[] roots;
	foreach (layer; layers)
		if (layer.present && layer.path.length)
			roots ~= buildNormalizedPath(layer.path);
	foreach (ref layer; layers)
	{
		if (!layer.present)
			continue;
		int budget = 80;
		bool[string] seen;
		seen[buildNormalizedPath(layer.path)] = true;
		layer.pages = childPages(layer.path, dirName(layer.path), roots, 0, budget, seen);
	}
}

string readLayerFile(string path, size_t maxBytes = 256 * 1024)
{
	if (!path.length || !exists(path) || !isFile(path))
		return "";
	try
	{
		auto txt = readText(path);
		if (txt.length > maxBytes)
			return txt[0 .. maxBytes] ~ "\n\n... (truncated at 256 KB)";
		return txt;
	}
	catch (Exception)
		return "";
}

private RuleLayer fileLayer(string id, string title, string place, string detail, string path)
{
	RuleLayer layer;
	layer.id = id;
	layer.title = title;
	layer.place = place;
	layer.detail = detail;
	layer.path = path;
	layer.present = path.length > 0 && exists(path) && isFile(path);
	return layer;
}

private struct RepoPlace
{
	string host;
	string owner;
}

private RepoPlace locateRepo(string codeRoot, string repoPath)
{
	RepoPlace place;
	if (!codeRoot.length || !repoPath.length)
		return place;
	string rel = relativePath(buildNormalizedPath(repoPath), buildNormalizedPath(codeRoot));
	if (!rel.length || rel[0] == '.')
		return place;
	string[] parts;
	foreach (part; pathSplitter(rel))
		parts ~= part;
	if (parts.length >= 2)
	{
		place.host = parts[0];
		place.owner = parts[1];
	}
	return place;
}

private string personalRulesPath(string codeRoot, string portable)
{
	string user = environment.get("GITHUB_USER", "AMDphreak");
	if (!user.length || !codeRoot.length)
		return "";
	foreach (name; ["user.md", "RULES.md"])
	{
		string candidate = buildPath(codeRoot, "github.com", user, "agent-rules", name);
		if (exists(candidate) && buildNormalizedPath(candidate) != buildNormalizedPath(portable))
			return candidate;
	}
	return "";
}

private RulePage[] childPages(string path, string rootDir, string[] layerRoots, int depth, ref int budget, ref bool[string] seen)
{
	if (depth >= 4 || budget <= 0)
		return [];
	string text;
	try
		text = readText(path);
	catch (Exception)
		return [];
	RulePage[] kids;
	foreach (refPath; referencedPages(text))
	{
		if (budget <= 0)
			break;
		string target = resolveInside(dirName(path), refPath);
		if (!target.length)
			continue;
		string norm = buildNormalizedPath(target);
		if (norm in seen)
			continue;
		if (isOtherLayerRoot(norm, layerRoots, buildNormalizedPath(path)))
			continue;
		seen[norm] = true;
		budget--;
		RulePage page;
		page.path = norm;
		page.label = relativePath(norm, rootDir).replace("\\", "/");
		page.children = childPages(norm, rootDir, layerRoots, depth + 1, budget, seen);
		kids ~= page;
	}
	return kids;
}

string[] referencedPages(string text)
{
	string[] found;
	bool[string] seen;
	void consider(string raw)
	{
		string cleaned = stripPageRef(raw);
		if (!cleaned.length || cleaned in seen)
			return;
		seen[cleaned] = true;
		found ~= cleaned;
	}

	size_t i;
	while (i < text.length)
	{
		if (text[i] == '`')
		{
			size_t end = i + 1;
			while (end < text.length && text[end] != '`')
				end++;
			if (end < text.length)
				consider(text[i + 1 .. end]);
			i = end < text.length ? end + 1 : end;
			continue;
		}
		if (i + 1 < text.length && text[i] == ']' && text[i + 1] == '(')
		{
			size_t end = i + 2;
			while (end < text.length && text[end] != ')' && text[end] != ' ' && text[end] != '\n')
				end++;
			consider(text[i + 2 .. end]);
			i = end;
			continue;
		}
		i++;
	}
	return found;
}

private string stripPageRef(string raw)
{
	if (!raw.length || raw.indexOf("..") >= 0 || raw.indexOf('*') >= 0 || raw.indexOf('$') >= 0 || raw.indexOf('{') >= 0)
		return "";
	if (raw.length >= 2 && raw[0 .. 2] == "./")
		raw = raw[2 .. $];
	auto hash = raw.indexOf("#");
	if (hash >= 0)
		raw = raw[0 .. hash];
	if (!(raw.endsWith(".md") || raw.endsWith(".mdc") || raw.endsWith(".adoc")))
		return "";
	if (raw.indexOf("://") >= 0)
		return "";
	return raw;
}

private string resolveInside(string fromDir, string refPath)
{
	if (!fromDir.length || !refPath.length)
		return "";
	string target = buildNormalizedPath(fromDir, refPath);
	if (!exists(target) || !isFile(target))
		return "";
	string rel = relativePath(target, buildNormalizedPath(fromDir));
	if (!rel.length || rel == "." || rel.startsWith(".."))
		return "";
	return target;
}

private bool isOtherLayerRoot(string path, string[] layerRoots, string ownRoot)
{
	foreach (root; layerRoots)
		if (root == path && root != ownRoot)
			return true;
	return false;
}

private bool fileContains(string path, string needle)
{
	if (!path.length || !exists(path))
		return false;
	try
		return readText(path).indexOf(needle) >= 0;
	catch (Exception)
		return false;
}

private JSONValue pageToJson(const RulePage p)
{
	JSONValue[] ch;
	foreach (c; p.children)
		ch ~= pageToJson(c);
	return JSONValue([
		"label": JSONValue(p.label),
		"path": JSONValue(p.path),
		"children": JSONValue(ch),
	]);
}

JSONValue layersToJson(const RuleLayer[] layers)
{
	JSONValue[] arr;
	foreach (l; layers)
	{
		JSONValue[] pages;
		foreach (p; l.pages)
			pages ~= pageToJson(p);
		arr ~= JSONValue([
			"id": JSONValue(l.id),
			"title": JSONValue(l.title),
			"place": JSONValue(l.place),
			"detail": JSONValue(l.detail),
			"path": JSONValue(l.path),
			"present": JSONValue(l.present),
			"pages": JSONValue(pages),
		]);
	}
	return JSONValue(arr);
}

unittest
{
	import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;

	auto root = buildPath(tempDir(), "arm-rule-layers-test");
	if (exists(root))
		rmdirRecurse(root);
	mkdirRecurse(buildPath(root, "github.com", "dev-centr", "agent-rules", "general"));
	mkdirRecurse(buildPath(root, "github.com", "dev-centr", "agent-rules", "skills"));
	scope (exit)
		if (exists(root))
			rmdirRecurse(root);

	auto rules = buildPath(root, "github.com", "dev-centr", "agent-rules");
	write(buildPath(rules, "user.md"), "See `general/extra.md`.\n");
	write(buildPath(rules, "general", "extra.md"), "Leaf\n");
	write(buildPath(rules, "general", "creator.md"), "house\n");
	write(buildPath(rules, "skills", "CATALOG.md"), "catalog\n");
	write(buildPath(rules, "AGENTS.md"), "This org adopts the house format default.\n");

	auto layers = resolveRuleLayers(root, "");
	assert(layers.length == 9);
	assert(layers[0].id == "portable" && layers[0].present);
	assert(layers[0].pages.length == 1);
	assert(layers[3].detail.indexOf("adopts") >= 0);
}
