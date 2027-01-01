import { createEffect, createSignal } from "solid-js";
import { For, Show, type JSX } from "@solidjs/web";
import {
  FONT_CLASSES,
  TOKEN_GROUPS,
  hslToHex,
  parseHex,
  parseHsl,
  solidUiPreviewVars,
  type FontClassName,
  type ThemeMode,
} from "@devcentr/theme-engine";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import {
  faceFitsClass,
  hasFontEdits,
  hasInputOverride,
  hasTokenEdits,
  registeredFonts,
  resetTheme,
  setThemeColors,
  setThemeFont,
  setTokenValue,
  themeEntries,
  themeFonts,
  themeInputColors,
  themeTokens,
} from "~/lib/theme";

function Preview(props: { id: string; scheme: ThemeMode }) {
  const style = (): JSX.CSSProperties => {
    const paint = themeTokens(props.id);
    const fonts = themeFonts(props.id);
    if (!paint) return {};
    const next: Record<string, string> = { ...solidUiPreviewVars(paint), "color-scheme": props.scheme };
    if (fonts) {
      for (const item of FONT_CLASSES) {
        const family = fonts[item.className];
        if (family) next[item.cssVar] = family;
      }
    }
    return next;
  };
  return (
    <div style={style()} class="border-y border-border bg-background font-sans text-foreground">
      <div class="grid gap-3 p-4 sm:grid-cols-[minmax(0,1fr)_11rem] sm:items-stretch">
        <div class="rounded-md border border-border bg-card p-3 shadow-tile">
          <div class="font-display text-sm font-semibold">Card title</div>
          <p class="mt-0.5 text-xs text-muted-foreground">Secondary text on a panel.</p>
          <p class="mt-1 font-mono text-[11px] text-muted-foreground">font-mono sample</p>
          <a href="#theme-preview" class="mt-1 inline-block text-xs" onClick={(e) => e.preventDefault()}>
            A link
          </a>
          <div class="mt-3 flex flex-wrap gap-2">
            <span class="inline-flex h-9 items-center rounded-md bg-primary px-3 text-sm font-medium text-primary-foreground">Primary</span>
            <span class="inline-flex h-9 items-center rounded-md bg-status-running/15 px-3 text-sm font-medium text-status-running">Synced</span>
            <span class="inline-flex h-9 items-center rounded-md bg-status-error/15 px-3 text-sm font-medium text-status-error">Blocked</span>
          </div>
        </div>
        <div class="flex flex-col justify-center gap-2 text-xs">
          <div class="rounded-md border border-toolbar-2-border bg-toolbar-2 px-2 py-1.5 font-medium text-toolbar-2-accent">Toolbar</div>
          <div class="rounded-md border border-toolbar-3-border bg-toolbar-3 px-2 py-1.5 font-medium text-toolbar-3-accent">Another toolbar</div>
        </div>
      </div>
    </div>
  );
}

export default function ThemeTune(props: { id: string | null; onOpenChange: (open: boolean) => void }) {
  const entry = () => themeEntries().find((item) => item.id === props.id) ?? null;
  const paint = () => (props.id ? themeTokens(props.id) : null);
  const [colorDrafts, setColorDrafts] = createSignal<string[]>([]);
  const [tokenDrafts, setTokenDrafts] = createSignal<Record<string, string>>({});
  const [fontDrafts, setFontDrafts] = createSignal<Record<string, string>>({});

  createEffect(
    () => (props.id ? themeInputColors(props.id) : ([] as string[])),
    (colors) => {
      setColorDrafts([...colors]);
    },
  );

  createEffect(
    () => paint(),
    (tokens) => {
      if (!tokens) return;
      setTokenDrafts((prev) => {
        const next = { ...prev };
        for (const group of TOKEN_GROUPS) {
          for (const item of group.items) {
            const hex = hslToHex(parseHsl(tokens[item.key]));
            const current = prev[item.key];
            if (!current || parseHex(current)) next[item.key] = hex;
          }
        }
        return next;
      });
    },
  );

  const writeInput = (index: number, value: string) => {
    const id = props.id;
    const item = entry();
    if (!id || !item) return;
    const next = themeInputColors(id).slice();
    next[index] = value;
    setColorDrafts(next);
    if (next.length === item.inputs && next.every((color) => parseHex(color))) setThemeColors(id, next);
  };

  const writeToken = (key: (typeof TOKEN_GROUPS)[number]["items"][number]["key"], value: string) => {
    const id = props.id;
    if (!id) return;
    setTokenDrafts((prev) => ({ ...prev, [key]: value }));
    if (parseHex(value)) setTokenValue(id, key, value);
  };

  createEffect(
    () => (props.id ? themeFonts(props.id) : null),
    (fonts) => {
      if (!fonts) return;
      setFontDrafts((prev) => {
        const next = { ...prev };
        for (const item of FONT_CLASSES) next[item.className] = fonts[item.className] ?? "";
        return next;
      });
    },
  );

  const writeFont = (className: FontClassName, family: string) => {
    const id = props.id;
    if (!id) return;
    setFontDrafts((prev) => ({ ...prev, [className]: family }));
    setThemeFont(id, className, family);
  };

  const dirty = () => (props.id ? hasInputOverride(props.id) || hasTokenEdits(props.id) || hasFontEdits(props.id) : false);

  return (
    <Dialog open={props.id != null} onOpenChange={props.onOpenChange}>
      <DialogContent class="flex h-[calc(100vh-2rem)] max-w-4xl flex-col gap-0 !overflow-hidden p-0">
        <Show when={entry()}>
          {(item) => (
            <>
              <div class="shrink-0 px-6 pb-3 pt-6">
                <DialogHeader>
                  <DialogTitle>Edit {item().name}</DialogTitle>
                  <DialogDescription>
                    {item().scheme === "dark" ? "Dark" : "Light"} theme. Input colors rebuild the variables. Every variable stays editable, including the ones that were derived. Each type class can use a different registered font.
                  </DialogDescription>
                </DialogHeader>
                <p class="mt-4 text-xs font-medium text-muted-foreground">Preview</p>
              </div>

              <Preview id={item().id} scheme={item().scheme} />

              <div class="flex min-h-0 flex-1 flex-col gap-4 overflow-y-auto px-6 py-4">
                <div>
                  <h2 class="text-sm font-semibold">Class fonts</h2>
                  <p class="mt-1 text-xs text-muted-foreground">
                    These classes are the ones the window already uses. A face registered here can be chosen on any theme.
                  </p>
                  <div class="mt-2 grid gap-3">
                    <For each={[...FONT_CLASSES]}>
                      {(fontClass) => {
                        const faces = () => registeredFonts().filter((face) => faceFitsClass(face, fontClass.className));
                        const current = () => fontDrafts()[fontClass.className] ?? themeFonts(item().id)?.[fontClass.className] ?? "";
                        const selected = () => faces().find((face) => face.family === current())?.id ?? "custom";
                        return (
                          <div class="grid gap-2 sm:grid-cols-[7rem_minmax(0,1fr)] sm:items-end">
                            <div>
                              <div class="text-sm font-medium">{fontClass.label}</div>
                              <div class="font-mono text-[11px] text-muted-foreground">{fontClass.className}</div>
                            </div>
                            <div class="grid gap-2 sm:grid-cols-[minmax(0,12rem)_minmax(0,1fr)]">
                              <label class="flex flex-col gap-1.5 text-sm font-medium">
                                Font
                                <select
                                  class="h-10 rounded-md border border-input bg-surface-1 px-2 text-sm"
                                  value={selected()}
                                  onChange={(e) => {
                                    const face = faces().find((item) => item.id === e.currentTarget.value);
                                    if (face) writeFont(fontClass.className, face.family);
                                  }}
                                >
                                  <For each={faces()}>{(face) => <option value={face.id}>{face.name}</option>}</For>
                                  <option value="custom">Custom stack</option>
                                </select>
                              </label>
                              <TextField value={current()} onChange={(value) => writeFont(fontClass.className, value)}>
                                <TextFieldLabel class="sr-only">{fontClass.label} family stack</TextFieldLabel>
                                <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
                              </TextField>
                            </div>
                          </div>
                        );
                      }}
                    </For>
                  </div>
                </div>

                <Show when={item().inputs > 0}>
                  <div>
                    <h2 class="text-sm font-semibold">Input colors</h2>
                    <div class="mt-2 flex flex-wrap items-end gap-3">
                      <For each={item().labels}>
                        {(label, index) => (
                          <div class="flex items-end gap-2">
                            <label class="flex flex-col gap-1.5 text-sm font-medium">
                              {label}
                              <input
                                type="color"
                                class="h-10 w-14 cursor-pointer rounded-md border border-input bg-surface-1 p-1"
                                value={parseHex(colorDrafts()[index()] ?? "") ? colorDrafts()[index()] : "#000000"}
                                onInput={(e) => writeInput(index(), e.currentTarget.value)}
                              />
                            </label>
                            <TextField class="w-32" value={colorDrafts()[index()] ?? ""} onChange={(value) => writeInput(index(), value)}>
                              <TextFieldLabel class="sr-only">{label} hex</TextFieldLabel>
                              <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
                            </TextField>
                          </div>
                        )}
                      </For>
                    </div>
                  </div>
                </Show>

                <div class="flex flex-col gap-4">
                  <For each={TOKEN_GROUPS}>
                    {(group) => (
                      <section>
                        <h2 class="text-sm font-semibold">{group.label}</h2>
                        <div class="mt-2 grid gap-3 sm:grid-cols-2">
                          <For each={group.items}>
                            {(tokenItem) => (
                              <div class="flex items-end gap-2">
                                <label class="flex min-w-0 flex-1 flex-col gap-1.5 text-sm font-medium">
                                  {tokenItem.label}
                                  <input
                                    type="color"
                                    class="h-10 w-full cursor-pointer rounded-md border border-input bg-surface-1 p-1"
                                    value={parseHex(tokenDrafts()[tokenItem.key] ?? "") ? tokenDrafts()[tokenItem.key] : "#000000"}
                                    onInput={(e) => writeToken(tokenItem.key, e.currentTarget.value)}
                                  />
                                </label>
                                <TextField
                                  class="w-28"
                                  value={tokenDrafts()[tokenItem.key] ?? ""}
                                  onChange={(value) => writeToken(tokenItem.key, value)}
                                >
                                  <TextFieldLabel class="sr-only">{tokenItem.label} hex</TextFieldLabel>
                                  <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
                                </TextField>
                              </div>
                            )}
                          </For>
                        </div>
                      </section>
                    )}
                  </For>
                </div>

                <Button
                  variant="outline"
                  aria-disabled={!dirty() ? "true" : undefined}
                  title={dirty() ? undefined : `${item().name} is already using its own colors and fonts`}
                  onClick={() => {
                    if (!props.id || !dirty()) return;
                    resetTheme(props.id);
                  }}
                >
                  Restore this theme
                </Button>
              </div>
            </>
          )}
        </Show>
      </DialogContent>
    </Dialog>
  );
}
