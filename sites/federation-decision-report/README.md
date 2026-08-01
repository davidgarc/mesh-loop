# Mesh Loop Federation Decision Site

A standalone, mobile-first reading experience for the completed Mesh Loop three-spike federation decision report.

The site preserves the report's central identity distinction:

- direct ambient does not preserve an original workload identity across distinct B01/B02 SPIFFE trust domains;
- the live-proven inter-domain design authenticates the B01 gateway at B02 ingress and the B02 ingress identity at the B02 workload; and
- exact B01 workload attribution would require a separately proven signed-assertion component.

## Local validation

```bash
npm install
npm test
npm run lint
```

The Sites deployment build is emitted by `npm run build`.
