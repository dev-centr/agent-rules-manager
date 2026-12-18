import type { Component } from "solid-js";
import type { ComponentProps } from "@solidjs/web";
import { omit } from "solid-js";

import { cn } from "~/lib/utils";

const Table: Component<ComponentProps<"table">> = (props) => {
  const others = omit(props, "class");
  return (
    <div class="relative w-full overflow-auto">
      <table class={cn("w-full caption-bottom text-sm", props.class)} {...others} />
    </div>
  );
};

const TableHeader: Component<ComponentProps<"thead">> = (props) => {
  const others = omit(props, "class");
  return <thead class={cn("[&_tr]:border-b", props.class)} {...others} />;
};

const TableBody: Component<ComponentProps<"tbody">> = (props) => {
  const others = omit(props, "class");
  return <tbody class={cn("[&_tr:last-child]:border-0", props.class)} {...others} />;
};

const TableRow: Component<ComponentProps<"tr">> = (props) => {
  const others = omit(props, "class");
  return <tr class={cn("border-b transition-colors hover:bg-surface-2/60", props.class)} {...others} />;
};

const TableHead: Component<ComponentProps<"th">> = (props) => {
  const others = omit(props, "class");
  return <th class={cn("h-9 px-2 text-left align-middle text-xs font-medium text-muted-foreground", props.class)} {...others} />;
};

const TableCell: Component<ComponentProps<"td">> = (props) => {
  const others = omit(props, "class");
  return <td class={cn("p-2 align-middle", props.class)} {...others} />;
};

export { Table, TableHeader, TableBody, TableHead, TableRow, TableCell };
