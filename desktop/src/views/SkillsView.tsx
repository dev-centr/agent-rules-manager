import { createEffect, createMemo, createSignal } from "solid-js";
import { For, Show } from "@solidjs/web";
import { openPath, readTextPreview, revealPath } from "~/api";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "~/components/ui/card";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "~/components/ui/table";
import { TextField, TextFieldInput } from "~/components/ui/text-field";
import { busyAction, runHarnessSync, selectedSkill, setNotice, setSelectedSkill, status } from "~/store";
import { cn } from "~/lib/utils";

function matrixVariant(state: string) {
  if (state === "linked") return "success" as const;
  if (state === "copied" || state === "personal-local") return "info" as const;
  if (state === "missing" || state === "broken" || state === "wrong-target") return "danger" as const;
  return "subtle" as const;
}

export default function SkillsView() {
  const [query, setQuery] = createSignal("");
  const [sourceFilter, setSourceFilter] = createSignal<"all" | "canonical" | "personal">("all");
  const [skillMdBody, setSkillMdBody] = createSignal("");
  const [skillMdLoading, setSkillMdLoading] = createSignal(false);

  const harnesses = () => status()?.harnesses ?? [];
  const skills = () => status()?.skills ?? [];
  const matrix = () => status()?.matrix ?? [];

  const cellMap = createMemo(() => {
    const map = new Map<string, (typeof matrix extends () => (infer U)[] ? U : never)>();
    for (const item of matrix()) {
      map.set(`${item.skill}::${item.harness}`, item);
    }
    return map;
  });

  const filteredSkills = createMemo(() => {
    const q = query().trim().toLowerCase();
    const src = sourceFilter();
    return skills().filter((s) => {
      if (src !== "all" && s.source !== src) return false;
      if (!q) return true;
      return (
        s.name.toLowerCase().includes(q) ||
        s.description.toLowerCase().includes(q) ||
        s.triggers.toLowerCase().includes(q)
      );
    });
  });

  const activeSkill = createMemo(
    () => filteredSkills().find((s) => s.name === selectedSkill()) ?? filteredSkills()[0] ?? null,
  );

  createEffect(
    () => activeSkill()?.skillMdPath ?? "",
    (path) => {
      if (!path || !activeSkill()?.hasSkillMd) {
        setSkillMdBody("");
        return;
      }
      setSkillMdLoading(true);
      void readTextPreview(path)
        .then((txt) => setSkillMdBody(txt))
        .catch((e) => setSkillMdBody(String(e)))
        .finally(() => setSkillMdLoading(false));
    },
  );

  return (
    <div class="mx-auto flex max-w-6xl flex-col gap-5">
      <header class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 class="font-display text-2xl font-semibold tracking-tight">Skills &amp; Cross-Harness Matrix</h1>
          <p class="mt-1 text-sm text-muted-foreground">
            Compare canonical and personal skills against each harness discovery root and repair broken links in one click.
          </p>
        </div>
        <Button size="sm" disabled={Boolean(busyAction())} onClick={() => void runHarnessSync({ all: true })}>
          Sync / Repair All
        </Button>
      </header>

      <div class="flex flex-wrap items-center gap-3">
        <TextField class="min-w-[16rem] flex-1" value={query()} onChange={setQuery}>
          <TextFieldInput placeholder="Search skills by name, trigger, or description…" />
        </TextField>
        <div role="group" aria-label="Skill source" class="inline-flex rounded-md border border-border-subtle p-0.5">
          <For each={["all", "canonical", "personal"] as const}>
            {(src) => (
              <button
                type="button"
                class={cn(
                  "h-8 rounded px-3 text-xs font-medium capitalize",
                  sourceFilter() === src ? "bg-surface-3 text-foreground" : "text-muted-foreground hover:text-foreground",
                )}
                onClick={() => setSourceFilter(src)}
              >
                {src}
              </button>
            )}
          </For>
        </div>
      </div>

      <div class="grid gap-4 xl:grid-cols-[minmax(0,1fr)_25rem]">
        <Card class="min-w-0 overflow-hidden">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>Skill ({filteredSkills().length})</TableHead>
                <For each={harnesses()}>
                  {(h) => (
                    <TableHead>
                      <div class="flex items-center gap-1.5 capitalize">
                        <span>{h.name}</span>
                        <button
                          type="button"
                          class="text-[11px] font-normal text-link underline underline-offset-2"
                          onClick={() => void runHarnessSync({ harness: h.name })}
                        >
                          sync
                        </button>
                      </div>
                    </TableHead>
                  )}
                </For>
              </TableRow>
            </TableHeader>
            <TableBody>
              <For each={filteredSkills()}>
                {(skill) => (
                  <TableRow
                    class={cn("cursor-pointer", activeSkill()?.name === skill.name && "bg-surface-2")}
                    onClick={() => setSelectedSkill(skill.name)}
                  >
                    <TableCell>
                      <div class="font-medium">{skill.name}</div>
                      <div class="flex items-center gap-1.5 text-[11px] text-muted-foreground">
                        <span>{skill.source}</span>
                        <Show when={skill.catalogStatus}>
                          <span>• {skill.catalogStatus}</span>
                        </Show>
                      </div>
                    </TableCell>
                    <For each={harnesses()}>
                      {(h) => {
                        const cell = () => cellMap().get(`${skill.name}::${h.name}`);
                        return (
                          <TableCell>
                            <Show when={cell()}>
                              {(c) => (
                                <Badge variant={matrixVariant(c().state)} title={c().actualTarget || c().installedPath}>
                                  {c().state}
                                </Badge>
                              )}
                            </Show>
                          </TableCell>
                        );
                      }}
                    </For>
                  </TableRow>
                )}
              </For>
            </TableBody>
          </Table>
        </Card>

        {/* SKILL.md Preview */}
        <Card class="h-fit">
          <Show
            when={activeSkill()}
            fallback={<CardContent class="py-8 text-sm text-muted-foreground">Select a skill row.</CardContent>}
          >
            {(skill) => (
              <>
                <CardHeader class="pb-2">
                  <div class="flex flex-wrap items-center justify-between gap-2">
                    <CardTitle class="text-base">{skill().name}</CardTitle>
                    <Badge variant="subtle">{skill().source}</Badge>
                  </div>
                  <CardDescription class="text-xs">{skill().description || skill().notes || skill().sourceDir}</CardDescription>
                  <div class="flex flex-wrap gap-1.5 pt-2">
                    <Button
                      variant="outline"
                      size="xs"
                      disabled={!skill().hasSkillMd}
                      onClick={() =>
                        void openPath(skill().skillMdPath).catch((e) =>
                          setNotice({ kind: "error", text: String(e) }),
                        )
                      }
                    >
                      Open SKILL.md
                    </Button>
                    <Button
                      variant="ghost"
                      size="xs"
                      onClick={() =>
                        void revealPath(skill().hasSkillMd ? skill().skillMdPath : skill().sourceDir).catch((e) =>
                          setNotice({ kind: "error", text: String(e) }),
                        )
                      }
                    >
                      Reveal
                    </Button>
                  </div>
                </CardHeader>
                <CardContent>
                  <Show when={skill().triggers}>
                    <p class="mb-2 text-xs text-muted-foreground">
                      <span class="font-semibold text-foreground">Triggers:</span> {skill().triggers}
                    </p>
                  </Show>
                  <Show
                    when={!skillMdLoading()}
                    fallback={<div class="arm-skel h-56 w-full" />}
                  >
                    <pre class="max-h-[28rem] overflow-auto rounded-md border border-border-subtle bg-terminal p-3 font-mono text-xs text-terminal-foreground">
                      {skillMdBody() || "(No SKILL.md found)"}
                    </pre>
                  </Show>
                </CardContent>
              </>
            )}
          </Show>
        </Card>
      </div>
    </div>
  );
}
