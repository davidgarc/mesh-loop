# ADR 0005: Localhost Demo Links

## Status

Accepted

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
