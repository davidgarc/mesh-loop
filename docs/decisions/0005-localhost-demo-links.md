# ADR 0005: Localhost Demo Links

## Status

Superseded by [ADR 0006](0006-ingress-published-demo-urls.md). The
managed-port-forward approach was unreliable in practice: kubectl SPDY tunnels
dropped silently during demos and were not auto-restarted, leaving dead tabs.
A `sudo make demo` invocation also left `.demo/port-forwards/*.pid` and the
kubectl child processes owned by root, so a subsequent non-sudo run could not
clean them up.

## Context

The executive demo needs stable Portal, Argo CD, Kiali, and Grafana URLs, but
the platform intentionally avoids external DNS, cloud load balancers, and
host-specific GUI automation. Updating `/etc/hosts` may require an interactive
sudo prompt, which is not acceptable for acceptance tests.

## Decision

`make demo` starts managed `kubectl port-forward` processes on stable localhost
ports and attempts to add friendly `*.mesh.local` host aliases
non-interactively. If the host file cannot be changed, the localhost URLs remain
the supported path.

## Consequences

- The demo remains fully local and acceptance-friendly.
- Browser URLs are deterministic across machines.
- `/etc/hosts` management is best-effort rather than a hard dependency.
