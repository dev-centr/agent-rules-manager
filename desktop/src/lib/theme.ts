import { createSignal } from "solid-js";
import {
  FONT_CLASSES,
  createThemeStore,
  faceFitsClass,
  formatThemeDiscussionBody,
  inputLabels,
  serializeTheme,
  type FontClassName,
  type FontFace,
  type ThemeDocument,
  type ThemeEntry,
  type ThemeFontMap,
  type ThemeMode,
  type ThemeTokens,
} from "@devcentr/theme-engine";

export type { FontClassName, FontFace, ThemeDocument, ThemeEntry, ThemeFontMap, ThemeMode, ThemeTokens };
export { FONT_CLASSES, faceFitsClass, serializeTheme, inputLabels };

const APP_FONTS: ThemeFontMap = {
  "font-sans": '"Inter Variable", "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif',
  "font-display": '"Inter Variable", "Segoe UI Variable Display", "Segoe UI", system-ui, sans-serif',
  "font-mono": '"JetBrains Mono Variable", "Cascadia Mono", Consolas, ui-monospace, monospace',
};

const APP_FACES: FontFace[] = [
  {
    id: "inter",
    name: "Inter",
    family: APP_FONTS["font-sans"]!,
    roles: ["sans"],
  },
  {
    id: "inter-display",
    name: "Inter Display",
    family: APP_FONTS["font-display"]!,
    roles: ["display"],
  },
  {
    id: "jetbrains-mono",
    name: "JetBrains Mono",
    family: APP_FONTS["font-mono"]!,
    roles: ["mono"],
  },
  {
    id: "cascadia-mono",
    name: "Cascadia Mono",
    family: '"Cascadia Mono", Consolas, ui-monospace, monospace',
    roles: ["mono"],
  },
];

const store = createThemeStore({
  storageKey: "agent-rules-theme-settings",
  defaultFonts: APP_FONTS,
  fonts: APP_FACES,
});
const [version, setVersion] = createSignal(0);
store.subscribe(() => setVersion((n) => n + 1));

export function theme(): ThemeMode {
  version();
  return store.theme();
}
export function isOverridden(): boolean {
  version();
  return store.isOverridden();
}
export function themeEntries(): ThemeEntry[] {
  version();
  return store.themeEntries();
}
export function lightThemeId(): string {
  version();
  return store.lightThemeId();
}
export function darkThemeId(): string {
  version();
  return store.darkThemeId();
}
export function themeTokens(id: string): ThemeTokens | null {
  version();
  return store.themeTokens(id);
}
export function themeInputColors(id: string): string[] {
  version();
  return store.themeInputColors(id);
}
export function hasInputOverride(id: string): boolean {
  version();
  return store.hasInputOverride(id);
}
export function hasTokenEdits(id: string): boolean {
  version();
  return store.hasTokenEdits(id);
}
export function themeFonts(id: string): ThemeFontMap | null {
  version();
  return store.themeFonts(id);
}
export function registeredFonts(): FontFace[] {
  version();
  return store.registeredFonts();
}
export function hasFontEdits(id: string): boolean {
  version();
  return store.hasFontEdits(id);
}

export const toggleTheme = () => store.toggleTheme();
export const selectTheme = (id: string) => store.selectTheme(id);
export const setThemeColors = (id: string, colors: string[]) => store.setThemeColors(id, colors);
export const setTokenValue = (id: string, key: keyof ThemeTokens, value: string) =>
  store.setTokenValue(id, key, value);
export const setThemeFont = (id: string, className: string, family: string) => store.setThemeFont(id, className, family);
export const resetTheme = (id: string) => store.resetTheme(id);
export const clearThemeColors = (id: string) => store.clearThemeColors(id);
export const saveCustomTheme = (doc: ThemeDocument) => store.saveCustomTheme(doc);
export const deleteCustomTheme = (id: string) => store.deleteCustomTheme(id);
export const importThemeText = (text: string) => store.importThemeText(text);
export const documentFor = (id: string) => store.documentFor(id);
export const discussionBody = (doc: ThemeDocument) => formatThemeDiscussionBody("Agent Rules Manager", doc);
export const initTheme = () => store.init();
