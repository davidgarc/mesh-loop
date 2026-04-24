import * as React from "react";

import { cn } from "../../lib/utils";

export function Card({
  className,
  ...props
}: React.HTMLAttributes<HTMLDivElement>): JSX.Element {
  return (
    <section
      className={cn(
        "rounded-[2rem] border border-white/60 bg-white/75 p-6 shadow-panel backdrop-blur-xl",
        className,
      )}
      {...props}
    />
  );
}
