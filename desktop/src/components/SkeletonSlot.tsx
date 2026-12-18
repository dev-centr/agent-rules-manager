import { Show, type JSX } from "@solidjs/web";
import { cn } from "~/lib/utils";

/** Layout-locked loading placeholder slot matching its loaded component box height/width. */
export function SkeletonSlot(props: {
  loading: boolean;
  class?: string;
  strong?: boolean;
  children: JSX.Element;
}) {
  return (
    <Show
      when={!props.loading}
      fallback={<div class={cn("arm-skel", props.strong && "arm-skel-strong", props.class)} aria-hidden="true" />}
    >
      {props.children}
    </Show>
  );
}
