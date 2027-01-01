// Applies saved theme before first paint. Keep in sync with src/lib/theme.ts.
(function () {
  var VARS = [
    "--surface-0", "--surface-1", "--surface-2", "--surface-3",
    "--border-subtle", "--border-strong",
    "--toolbar-1", "--toolbar-1-border",
    "--toolbar-2", "--toolbar-2-border", "--toolbar-2-accent",
    "--toolbar-3", "--toolbar-3-border", "--toolbar-3-accent",
    "--text-primary", "--text-muted",
    "--copper", "--copper-ink",
    "--link", "--link-hover",
    "--shadow-color",
    "--status-running", "--status-paused", "--status-stopped", "--status-push", "--status-error",
    "--kind-server", "--kind-folder", "--kind-gui", "--kind-run",
    "--terminal", "--terminal-foreground", "--terminal-muted",
    "--destructive-foreground",
    "--font-sans", "--font-display", "--font-mono"
  ];
  var dark = window.matchMedia("(prefers-color-scheme: dark)").matches;
  var system = dark ? "dark" : "light";
  var mode = system;
  var applied = null;
  try {
    var saved = JSON.parse(localStorage.getItem("agent-rules-theme-settings") || "null");
    if (saved && (saved.v === 1 || saved.v === 2)) {
      var choice = saved.mode;
      if (choice && choice.system === system && (choice.theme === "light" || choice.theme === "dark")) {
        mode = choice.theme;
      } else if (choice) {
        saved.mode = null;
        localStorage.setItem("agent-rules-theme-settings", JSON.stringify(saved));
      }
      if (saved.applied && saved.applied[mode]) applied = saved.applied[mode];
    }
  } catch (e) {}
  var root = document.documentElement;
  root.classList.toggle("dark", mode === "dark");
  root.style.colorScheme = mode;
  if (applied) {
    for (var i = 0; i < VARS.length; i++) {
      var name = VARS[i];
      if (typeof applied[name] === "string") root.style.setProperty(name, applied[name]);
    }
  }
})();
