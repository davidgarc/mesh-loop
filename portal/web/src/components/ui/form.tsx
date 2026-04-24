import * as React from "react";

import { cn } from "../../lib/utils";

export function Label({
  className,
  ...props
}: React.LabelHTMLAttributes<HTMLLabelElement>): JSX.Element {
  return (
    <label
      className={cn("text-xs font-black uppercase tracking-[0.22em] text-slate-500", className)}
      {...props}
    />
  );
}

export function Input({
  className,
  ...props
}: React.InputHTMLAttributes<HTMLInputElement>): JSX.Element {
  return (
    <input
      className={cn(
        "h-11 w-full rounded-2xl border border-input bg-white/80 px-4 text-sm text-foreground outline-none transition placeholder:text-slate-400 focus:border-slate-900 focus:ring-2 focus:ring-ring",
        className,
      )}
      {...props}
    />
  );
}

export function Select({
  className,
  ...props
}: React.SelectHTMLAttributes<HTMLSelectElement>): JSX.Element {
  return (
    <select
      className={cn(
        "h-11 w-full rounded-2xl border border-input bg-white/80 px-4 text-sm text-foreground outline-none transition focus:border-slate-900 focus:ring-2 focus:ring-ring",
        className,
      )}
      {...props}
    />
  );
}

export function Textarea({
  className,
  ...props
}: React.TextareaHTMLAttributes<HTMLTextAreaElement>): JSX.Element {
  return (
    <textarea
      className={cn(
        "min-h-28 w-full rounded-2xl border border-input bg-white/80 px-4 py-3 text-sm text-foreground outline-none transition placeholder:text-slate-400 focus:border-slate-900 focus:ring-2 focus:ring-ring",
        className,
      )}
      {...props}
    />
  );
}
