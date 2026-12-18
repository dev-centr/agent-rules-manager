import type { JSX, ValidComponent } from "@solidjs/web";
import { omit } from "solid-js";

import * as ButtonPrimitive from "@kobalte/core/button";
import type { PolymorphicProps } from "@kobalte/core/polymorphic";
import type { VariantProps } from "class-variance-authority";
import { cva } from "class-variance-authority";

import { cn } from "~/lib/utils";

const buttonVariants = cva(
  "inline-flex items-center justify-center gap-2 whitespace-nowrap rounded-md text-sm font-medium ring-offset-background transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:pointer-events-none disabled:opacity-50 aria-disabled:opacity-55 aria-disabled:shadow-none [&_svg]:pointer-events-none [&_svg]:size-4 [&_svg]:shrink-0",
  {
    variants: {
      variant: {
        default: "bg-primary text-primary-foreground shadow-tile hover:bg-primary/90",
        destructive: "bg-destructive text-destructive-foreground hover:bg-destructive/90",
        outline: "border border-border-strong/70 bg-surface-1 hover:bg-surface-2 hover:text-foreground",
        secondary: "bg-secondary text-secondary-foreground hover:bg-surface-3",
        ghost: "hover:bg-surface-2 hover:text-foreground",
        quiet: "text-muted-foreground hover:bg-surface-2 hover:text-foreground",
        link: "h-auto px-0 text-link underline underline-offset-4 hover:text-link-hover",
      },
      size: {
        default: "h-9 px-4 py-2",
        sm: "h-8 px-3 text-xs",
        xs: "h-7 min-w-[24px] px-2.5 text-xs",
        lg: "h-10 px-6",
        icon: "size-9",
      },
    },
    defaultVariants: {
      variant: "default",
      size: "default",
    },
  },
);

type ButtonProps<T extends ValidComponent = "button"> = ButtonPrimitive.ButtonRootProps<T> &
  VariantProps<typeof buttonVariants> & { class?: string | undefined; children?: JSX.Element };

const Button = <T extends ValidComponent = "button">(props: PolymorphicProps<T, ButtonProps<T>>) => {
  const others = omit(props as ButtonProps, "variant", "size", "class");
  return (
    <ButtonPrimitive.Root
      class={cn(buttonVariants({ variant: props.variant, size: props.size }), props.class)}
      {...others}
    />
  );
};

export { Button, buttonVariants };
export type { ButtonProps };
