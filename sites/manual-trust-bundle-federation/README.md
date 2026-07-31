# Mesh Loop architecture guide site

This directory is the Codex Sites wrapper for the publishable Mesh Loop manual
trust-bundle federation guide.

The canonical publication sources remain in:

- `../../docs/manual-trust-bundle-federation.html`
- `../../docs/manual-trust-bundle-federation.md`

The wrapper has one route (`/`). During development and every build, the
`sync-guide` script copies the canonical standalone HTML byte-for-byte to the
generated, ignored file `public/guide.html`. The root route presents that file
in a same-origin, full-viewport frame. This keeps one authoritative HTML source
while satisfying the Sites runtime and packaging contract.

## Requirements

- Node.js `>=22.13.0`

## Validate locally

```bash
npm install
npm test
npm run lint
```

`npm test` builds the Sites artifact, checks the server-rendered wrapper, and
verifies that the generated guide is byte-for-byte identical to the canonical
HTML document.

## Source boundaries

This site contains publication plumbing only. It does not configure clusters,
Istio, PKI, authorization policy, observability, or any other Mesh Loop product
or infrastructure implementation.
