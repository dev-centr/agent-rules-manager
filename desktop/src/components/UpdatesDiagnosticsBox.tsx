import { onCleanup } from "solid-js";
import { invoke } from "@tauri-apps/api/core";
import { createTauriAppEssentialsClient } from "@devcentr/app-essentials/tauri";
import { mountUpdatesDiagnosticsPanel } from "@devcentr/configui-web/dom";

/** Standardized 3-card Updates & Diagnostics Settings section backed by app-essentials + configui-web. */
export function UpdatesDiagnosticsBox() {
  const bridge = createTauriAppEssentialsClient(invoke);
  let dispose: (() => void) | undefined;

  onCleanup(() => {
    dispose?.();
    dispose = undefined;
  });

  return (
    <div
      class="w-full"
      ref={(el: HTMLDivElement) => {
        dispose?.();
        dispose = mountUpdatesDiagnosticsPanel(el, {
          bridge,
          onOpenExternal: (url: string) => void invoke("open_url", { url }),
        });
      }}
    />
  );
}
