import * as React from "react";

import { cn } from "../../lib/utils";

type ButtonProps = React.ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: "primary" | "secondary" | "ghost";
};

export function Button({ className, variant = "primary", ...props }: ButtonProps): JSX.Element {
  return (
    <button
      className={cn(
        "inline-flex items-center justify-center rounded-full px-5 py-2.5 text-sm font-bold transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring disabled:pointer-events-none disabled:opacity-50",
        variant === "primary" &&
          "bg-primary text-primary-foreground shadow-panel hover:-translate-y-0.5 hover:bg-slate-950",
        variant === "secondary" &&
          "border border-border bg-white/70 text-foreground hover:bg-white",
        variant === "ghost" && "text-muted-foreground hover:bg-white/50 hover:text-foreground",
        className,
      )}
      {...props}
    />
  );
}
