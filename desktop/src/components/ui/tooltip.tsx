import type { Component } from "solid-js";
import type { ValidComponent } from "@solidjs/web";
import { omit } from "solid-js";

import type { PolymorphicProps } from "@kobalte/core/polymorphic";
import * as TooltipPrimitive from "@kobalte/core/tooltip";

import { cn } from "~/lib/utils";

const TooltipTrigger = TooltipPrimitive.Trigger;

const Tooltip: Component<TooltipPrimitive.TooltipRootProps> = (props) => {
  return <TooltipPrimitive.Root gutter={6} openDelay={350} {...props} />;
};

type TooltipContentProps<T extends ValidComponent = "div"> = TooltipPrimitive.TooltipContentProps<T> & {
  class?: string | undefined;
};

const TooltipContent = <T extends ValidComponent = "div">(props: PolymorphicProps<T, TooltipContentProps<T>>) => {
  const others = omit(props as TooltipContentProps, "class");
  return (
    <TooltipPrimitive.Portal>
      <TooltipPrimitive.Content
        class={cn(
          "z-50 max-w-xs origin-[var(--kb-popover-content-transform-origin)] overflow-hidden rounded-md border border-border-subtle bg-popover px-3 py-1.5 text-xs text-popover-foreground shadow-lift animate-in fade-in-0 zoom-in-95",
          props.class,
        )}
        {...others}
      />
    </TooltipPrimitive.Portal>
  );
};

export { Tooltip, TooltipTrigger, TooltipContent };
