# P7 resilience and upgrade preflight — PARTIAL LIVE-PROVEN / RELEASE BLOCKED

- Run ID: `20260804T173706Z-p7-upgrade-preflight`
- Date/time zone: 2026-08-04, America/Chicago
- Frozen ambient rollback baseline: `2228362abe9a8c14995b299fffe6e5f58bae6c56`
- Accepted P7 preflight source: `322505a4af6481d984452404ecc7f40e370b09f7`
- Live runtime Git revision: `1868a156b219626251cffe24b80743d67f37cdfc`
- B01 rotation ID: `p7-20260804-release4`
- Final live authorization state: exact B01 checkout grant revoked; B02 default-deny retained
- Release decision: **BLOCK** until the approval-gated mixed-version canary,
  exact clean-room lifecycle, final evidence validation, and owner sign-off pass

## Scope and evidence boundary

This checkpoint freezes the completed B01 root/issuer rotation, emergency
relationship revoke/recovery, serial source-node restart rehearsal, and the
read-only mixed-version upgrade preflight. It is not the final P7 evidence set.
No Istio canary revision was installed during this run, and the legacy ambient
rollback tree and runtime were not mutated.

The ignored local state contains public metadata and operational checkpoints
under `.demo/federation/p7` and `.demo/federation/pki/rotations`. Private issuer
and root material remains local and is intentionally excluded from this
summary. Retired private material has not yet been destroyed because the final
clean-room/rollback acceptance and explicit destruction boundary are pending.

## B01 root and issuer rotation

The accepted rotation was limited to B01. It introduced a new B01 root,
reconciled an old/new public-root overlap, rotated `b01-a` before `b01-b`,
refused premature old-root retirement, waited for the recorded old-leaf
lifetime gate, removed the old root, and restored normal issuance TTL.

| Evidence | Accepted value |
| --- | --- |
| Rotation stage | `retired` |
| Rehearsal TTL status | `restored` |
| Rehearsal TTL | `10m` |
| Old B01 root fingerprint | `EB283B291DE3F9ED09D842DD6AED91744AF784AEC843C5C5B15357473D0D9D60` |
| New B01 root fingerprint | `BB84CD6E7A00CEB5507B65C75A91E59D5FCD4DC181391DE75F1C2E941BBB2F99` |
| B02 root fingerprint | `3092E1070FDE030CEA27C7F0C5EA0EF89755D5F9BE4B784EE389099BAC5FB272` |
| Overlap runtime revision | `1ca478617a12c4e6cde83e98529c47bb0963c446` |
| Retirement runtime revision | `6bf4033582202030825b613f143051349c5305c0` |
| Normal-TTL restore revision | `fca67c0be195217169f811d0f467bd25dc7095bb` |

The stage matrices retained exact public-root binding, effective multi-root
SDS, `AUTO_PASSTHROUGH :15443`, exact SNI and B02 SAN, the original B01 workload
peer at the B02 sidecar, and the authorization expectation selected for that
stage. No `trustDomainAliases`, shared roots, gateway TLS termination, or
translated identity was introduced.

## Emergency relationship revoke and recovery

The bilateral public-root relationship was removed and restored through
forward runtime-Git commits. The relationship status is `recovered`.

| Stage | Runtime Git revision |
| --- | --- |
| Base | `314d0847c10b1bd6b44eab61f7dc96ac439e372b` |
| Emergency revoke | `1465ff67b72042b5cd1c36e8c397aecbccf0d515` |
| Recovery | `a89da985c86297bb9837a8bb30bcefa3d41505bf` |

The revoke matrix required trust failure and relationship absence, not an
authorization-only denial. Recovery restored the bounded trust relationship
and full rotated-root matrix. The final runtime later returned to the secure
grant-revoked revision `1868a156b219626251cffe24b80743d67f37cdfc`.

## Serial restart and failover rehearsal

`tests/federation/p7-restart.sh` was executed serially at source
`8859ea749cf69ea023850a8ef3d6ef53adff83ed`:

1. `b01-a` was stopped; five fresh B01 connection attempts survived through
   `b01-b`; `b01-a` recovered to its exact owned networks and full matrix.
2. `b01-b` was stopped; five fresh B01 connection attempts survived through
   `b01-a`; `b01-b` recovered to its exact owned networks and full matrix.

The terminal check retained all four Argo Applications `Synced`/`Healthy` at
runtime revision `1868a156b219626251cffe24b80743d67f37cdfc`. The restart stdout
was not retained as a standalone raw artifact, so final clean-room evidence
must repeat or capture the required lifecycle output before release acceptance.

## Upgrade distribution and read-only preflight

The guarded runner selects the supported adjacent Istio patch `1.29.6` and the
pinned/final version `1.30.3`. Both local platform archives, both `istioctl`
clients, and both gateway/Istiod charts passed exact version and chart metadata
checks.

| Distribution | SHA-256 |
| --- | --- |
| Istio `1.29.6` `osx-arm64` | `240329f98b3819ec6840907eeec822f4016c853533de6659c950c167370d162a` |
| Istio `1.30.3` `osx-arm64` | `4d78e3effac3253c9348cef73563af405dc3429bea9536eae98a724ee81761c7` |

Read-only `istioctl x precheck` passed for `b01-a` and `b02-a` in both the
adjacent-install and forward-to-pinned directions. Revisioned Helm rendering
preserved each accepted effective MeshConfig and bound foreign public root,
while changing only `defaultConfig.discoveryAddress` to
`istiod-p7-1-29-6.istio-system.svc:15012`.

The pristine live matrix then proved:

- all 18 workload/gateway proxies exclusively associated with the expected
  default Istio `1.30.3` control plane and reported synchronized xDS;
- no adjacent Helm release or any of the 17 exact revision-owned resources
  existed in any workload cluster;
- all B01 same-domain routes returned exact serving-cluster markers;
- all B02 same-domain routes reached the intended destination sidecar and were
  denied by the retained default-deny with original peer
  `spiffe://b02.mesh.local/ns/pricing/sa/pricing`; and
- the full rotated-root, pass-through, SNI/SAN, original-peer, negative, reverse,
  and secure grant-revoked matrix passed at the frozen runtime revision.

The captured gateway identities that the live rehearsal must preserve are:

| Cluster | Service UID | ClusterIP | LoadBalancer IP |
| --- | --- | --- | --- |
| `b01-a` | `6d21e78a-ed26-43ee-b953-11477dbe7425` | `10.102.164.92` | `10.212.255.200` |
| `b02-a` | `c4375b2c-ed91-4ad8-b1a1-d05fe93d7f8d` | `10.104.244.129` | `10.214.255.200` |

The preflight stage is `prepared`. The mutation modes still refuse before any
cluster access unless the exact operator approval contract is supplied.

## Hostile review and remaining gates

The bounded hostile review first blocked the runner for a baseline Istiod
discovery address, an unauthenticated rollback distribution, hidden Helm
uninstall failures, and use of Istio `1.29.6` table output as JSON. The accepted
source rewrites the revision-specific discovery address, verifies both complete
distributions, inventories all 17 revision resources, propagates uninstall
failures, and uses the verified `1.30.3` client for structured association proof
against both revisions. Re-review returned **ACCEPT** with no actionable
findings.

Release remains blocked on:

1. explicit change-window approval and the live serial `b01-a`, then `b02-a`,
   mixed-version canary with automatic and final restoration to `1.30.3`;
2. exact target nuke, ambient-baseline restoration proof, and clean-room target
   reproduction;
3. retained raw/sanitized final evidence, validator completion, and accountable
   owner sign-off; and
4. approved retirement/destruction of obsolete local private key material.
