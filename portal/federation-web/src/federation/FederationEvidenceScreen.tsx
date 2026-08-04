import { useQuery } from "@tanstack/react-query";
import {
  AlertTriangle,
  ArrowRight,
  Check,
  CircleDashed,
  FileClock,
  Fingerprint,
  GitCommitHorizontal,
  LoaderCircle,
  LockKeyhole,
  RadioTower,
  RefreshCw,
  X,
} from "lucide-react";
import type { ReactNode } from "react";

import { getFederationState } from "../api";
import type {
  FederationEffectiveState,
  FederationProbe,
  FederationState,
  FederationWorkload,
} from "../types";

const CHECKOUT_PRINCIPAL = "spiffe://b01.mesh.local/ns/checkout/sa/checkout";
const PRICING_PRINCIPAL = "spiffe://b02.mesh.local/ns/pricing/sa/pricing";

type EvidenceStatus = "pending" | "verified" | "stale" | "failed";

const journey = [
  {
    id: "no-foreign-bundle",
    aliases: ["r07", "trust-removed", "local-roots", "no-bundle"],
    number: "01",
    label: "Local roots only",
    action: "TRUST REMOVED",
    expected: 503,
    detail: "Foreign root absent. TLS cannot establish; the B02 application is not reached.",
  },
  {
    id: "trust-bound-denied",
    aliases: ["r08", "trust-bound", "default-deny", "bundles-no-allow"],
    number: "02",
    label: "Trust bound",
    action: "DEFAULT DENY",
    expected: 403,
    detail: "Identity is authenticated across domains, but no workload allow exists.",
  },
  {
    id: "exact-grant",
    aliases: ["r09", "grant", "exact-allow", "approved-caller"],
    number: "03",
    label: "Exact grant",
    action: "CHECKOUT → PRICING",
    expected: 200,
    detail: "Only the canonical B01 checkout principal may reach B02 pricing.",
  },
  {
    id: "sibling-denied",
    aliases: ["r10", "sibling", "sibling-identity"],
    number: "04",
    label: "Sibling probe",
    action: "NON-GRANTED PRINCIPAL",
    expected: 403,
    detail: "A sibling B01 identity stays denied; trust never widens authorization.",
  },
  {
    id: "revoked-denied",
    aliases: ["r14", "revoke", "revoked", "final-denial"],
    number: "05",
    label: "Revoke",
    action: "LISTENER CONVERGED",
    expected: 403,
    detail: "The original caller is denied after the exact principal disappears from xDS.",
  },
] as const;

/** Read-only federation evidence surface; it intentionally exposes no mutation API. */
export function FederationEvidenceScreen(): JSX.Element {
  const stateQuery = useQuery({
    queryKey: ["federation-state"],
    queryFn: getFederationState,
    refetchInterval: (query) => {
      const state = query.state.data;
      return !state?.effective.available || state.effective.stale ? 4_000 : 15_000;
    },
  });
  const state = stateQuery.data;
  const source = state?.workloads.find((workload) => workload.id === "b01-checkout");
  const destination = state?.workloads.find((workload) => workload.id === "b02-pricing");
  const relationship = state?.trustRelationships.find(
    (item) => item.id === "b02-trusts-b01",
  );
  const grant = state?.grants.find((item) => item.id === "b01-checkout-to-b02-pricing");

  return (
    <main className="federation-console" data-testid="federation-evidence">
      <section className="federation-masthead" aria-labelledby="federation-title">
        <div>
          <p className="federation-kicker">
            <span>OPS / FED-01</span>
            <span>B01 → B02</span>
            <span>{formatTime(state?.observedAt)}</span>
          </p>
          <h2 id="federation-title">Federation evidence</h2>
          <p className="federation-deck">
            One exact identity. One direction. Trust establishes who the caller is;
            destination-owned policy decides what it may do.
          </p>
        </div>
        <div className="federation-topology-mark" aria-label="Topology revision">
          <span>TOPOLOGY REV</span>
          <strong>{shortRevision(state?.topologyRevision)}</strong>
        </div>
      </section>

      <section className="federation-route" aria-label="Selected federation route">
        <PrincipalCard
          code="B01"
          label="SOURCE / CHECKOUT"
          workload={source}
          fallbackPrincipal={CHECKOUT_PRINCIPAL}
        />
        <div className="federation-direction" aria-hidden="true">
          <span>ONE WAY</span>
          <ArrowRight />
        </div>
        <PrincipalCard
          code="B02"
          label="DESTINATION / PRICING"
          workload={destination}
          fallbackPrincipal={PRICING_PRINCIPAL}
        />
      </section>

      {stateQuery.isLoading && <LoadingPanel />}
      {stateQuery.error && (
        <div className="federation-alert federation-alert--error" role="alert">
          <AlertTriangle />
          <div>
            <strong>Evidence adapter unavailable</strong>
            <p>{(stateQuery.error as Error).message}</p>
          </div>
          <button type="button" onClick={() => void stateQuery.refetch()}>
            Retry
          </button>
        </div>
      )}

      {state && (
        <>
          <section
            className="federation-state-grid"
            aria-label="Desired reconciled and effective state"
          >
            <StatePanel
              order="01"
              title="Desired"
              subtitle="Git intent"
              status={desiredStatus(state)}
              revision={state.desired.revision}
              observedAt={state.desired.observedAt}
              icon={<GitCommitHorizontal />}
            >
              <EvidenceLine
                label="Trust binding"
                value={relationship?.desiredBound ? "present" : "absent"}
              />
              <EvidenceLine label="Exact grant" value={grant?.desiredPresent ? "present" : "absent"} />
              <EvidenceLine label="Mutation path" value="runtime Git only" />
            </StatePanel>
            <StatePanel
              order="02"
              title="Reconciled"
              subtitle="Argo observation"
              status={reconciliationStatus(state)}
              revision={state.reconciliation.desiredRevision}
              observedAt={state.reconciliation.observedAt}
              icon={<RefreshCw />}
              warning="Control-plane only — not traffic proof"
            >
              {state.reconciliation.applications.length === 0 ? (
                <EvidenceLine label="Applications" value="not reported" muted />
              ) : (
                state.reconciliation.applications.map((application) => (
                  <EvidenceLine
                    key={`${application.cluster}-${application.name}`}
                    label={`${application.cluster} / ${application.name}`}
                    value={`${application.syncStatus} · ${application.healthStatus}`}
                    muted={!application.matchesDesiredRevision}
                  />
                ))
              )}
            </StatePanel>
            <StatePanel
              order="03"
              title="Effective"
              subtitle="Runtime observation"
              status={effectiveStatus(state)}
              revision={state.effective.evidenceRevision}
              observedAt={state.effective.observedAt}
              icon={<RadioTower />}
              warning="Traffic outcome requires probe evidence"
            >
              <EvidenceLine
                label="Evidence current"
                value={state.effective.current ? "yes" : "no"}
                muted={!state.effective.current}
              />
              <EvidenceLine
                label="Desired revision"
                value={shortRevision(state.effective.desiredRevision)}
                muted={state.effective.desiredRevision !== state.desired.revision}
              />
              <EvidenceLine label="Expires" value={formatTime(state.effective.expiresAt)} />
            </StatePanel>
          </section>

          <RevisionBinding state={state} />

          <section className="federation-journey" aria-labelledby="journey-title">
            <div className="federation-section-heading">
              <div>
                <span className="federation-section-index">EVIDENCE CHAIN / 05</span>
                <h3 id="journey-title">The result sequence</h3>
              </div>
              <p>503 → 403 → 200 → 403 → 403</p>
            </div>
            <ol>
              {journey.map((step) => {
                const probe = findProbe(state.effective.probes, step.id, step.aliases);
                const status = probeStatus(probe, step.expected, state.effective, step.id);
                return <JourneyStep key={step.id} step={step} probe={probe} status={status} />;
              })}
            </ol>
          </section>

          <section className="federation-handoff" aria-labelledby="handoff-title">
            <div>
              <LockKeyhole />
              <span>
                <small>READ-ONLY CANDIDATE</small>
                <h3 id="handoff-title">Evidence here cannot change the mesh.</h3>
              </span>
            </div>
            <p>
              Trust and authorization remain destination-owned GitOps operations. Use resource IDs
              <code>{relationship?.id || "b02-trusts-b01"}</code> and
              <code>{grant?.id || "b01-checkout-to-b02-pricing"}</code> in the approved operator workflow.
            </p>
          </section>
        </>
      )}
    </main>
  );
}

function PrincipalCard({
  code,
  label,
  workload,
  fallbackPrincipal,
}: {
  code: string;
  label: string;
  workload?: FederationWorkload;
  fallbackPrincipal: string;
}): JSX.Element {
  const fallbackName = label.split(" / ")[1].toLowerCase();
  return (
    <article className="federation-principal">
      <div className="federation-principal-code">{code}</div>
      <div>
        <span>{label}</span>
        <strong>{workload?.name || fallbackName}</strong>
        <code>{workload?.spiffeId || fallbackPrincipal}</code>
        <p>
          {workload?.clusters.join(" + ") || "clusters not reported"} · {workload?.owner || "owner not reported"}
        </p>
      </div>
    </article>
  );
}

function StatePanel({
  order,
  title,
  subtitle,
  status,
  revision,
  observedAt,
  icon,
  warning,
  children,
}: {
  order: string;
  title: string;
  subtitle: string;
  status: EvidenceStatus;
  revision: string | null;
  observedAt: string | null;
  icon: ReactNode;
  warning?: string;
  children: ReactNode;
}): JSX.Element {
  return (
    <article className={`federation-state federation-state--${status}`}>
      <header>
        <span className="federation-state-order">{order}</span>
        <div>
          <span>{subtitle}</span>
          <h3>{title}</h3>
        </div>
        <div className="federation-state-icon">{icon}</div>
      </header>
      <div className="federation-state-status">
        <StatusMark status={status} />
        <strong>{statusLabel(status)}</strong>
      </div>
      <dl>
        <div>
          <dt>Revision</dt>
          <dd>{shortRevision(revision)}</dd>
        </div>
        <div>
          <dt>Observed</dt>
          <dd>{formatTime(observedAt)}</dd>
        </div>
      </dl>
      <div className="federation-evidence-lines">{children}</div>
      {warning && <p className="federation-state-warning">{warning}</p>}
    </article>
  );
}

function EvidenceLine({
  label,
  value,
  muted = false,
}: {
  label: string;
  value: string;
  muted?: boolean;
}): JSX.Element {
  return (
    <div className={muted ? "is-muted" : ""}>
      <span>{label}</span>
      <strong>{value}</strong>
    </div>
  );
}

function RevisionBinding({ state }: { state: FederationState }): JSX.Element {
  const desiredBound =
    Boolean(state.desired.revision) && state.effective.desiredRevision === state.desired.revision;
  const applicationsBound =
    state.reconciliation.applications.length > 0 &&
    state.reconciliation.applications.every((application) => application.matchesDesiredRevision);
  const reconciliationBound =
    state.reconciliation.reconciled &&
    state.reconciliation.desiredRevision === state.desired.revision &&
    applicationsBound;
  const evidenceCurrent = state.effective.available && state.effective.current && !state.effective.stale;
  const bound = desiredBound && reconciliationBound && evidenceCurrent;

  return (
    <section className={`federation-binding ${bound ? "is-bound" : "is-unbound"}`}>
      <div className="federation-binding-label">
        <Fingerprint />
        <span>
          <small>EFFECTIVE REVISION BINDING</small>
          <strong>{bound ? "Evidence bound to current intent" : "Pending or stale evidence"}</strong>
        </span>
      </div>
      <div className="federation-binding-track">
        <BindingNode label="Desired" value={shortRevision(state.desired.revision)} ok={desiredBound} />
        <span className="federation-binding-line" />
        <BindingNode
          label="Reconciled"
          value={shortRevision(state.reconciliation.desiredRevision)}
          ok={reconciliationBound}
        />
        <span className="federation-binding-line" />
        <BindingNode
          label="Evidence"
          value={shortRevision(state.effective.evidenceRevision)}
          ok={evidenceCurrent}
        />
      </div>
      {!bound && <p>{state.effective.reason || "No current evidence is bound to this desired revision."}</p>}
    </section>
  );
}

function BindingNode({ label, value, ok }: { label: string; value: string; ok: boolean }): JSX.Element {
  return (
    <div className={ok ? "is-ok" : ""}>
      <span>{ok ? <Check /> : <FileClock />}</span>
      <small>{label}</small>
      <strong>{value}</strong>
    </div>
  );
}

function JourneyStep({
  step,
  probe,
  status,
}: {
  step: (typeof journey)[number];
  probe?: FederationProbe;
  status: EvidenceStatus;
}): JSX.Element {
  return (
    <li className={`federation-step federation-step--${status}`}>
      <div className="federation-step-number">{step.number}</div>
      <div className="federation-step-body">
        <span>{step.action}</span>
        <h4>{step.label}</h4>
        <p>{step.detail}</p>
        <div className="federation-step-meta">
          <span>{probe?.sourceCluster || "source —"}</span>
          <ArrowRight />
          <span>{probe?.destinationCluster || "destination —"}</span>
        </div>
      </div>
      <div className="federation-http">
        <span>EXPECTED</span>
        <strong>{step.expected}</strong>
        <small>
          observed {probe?.httpStatus ?? "—"} · {statusLabel(status)}
        </small>
      </div>
    </li>
  );
}

function StatusMark({ status }: { status: EvidenceStatus }): JSX.Element {
  if (status === "verified") return <Check aria-hidden="true" />;
  if (status === "failed") return <X aria-hidden="true" />;
  if (status === "stale") return <AlertTriangle aria-hidden="true" />;
  return <CircleDashed aria-hidden="true" />;
}

function LoadingPanel(): JSX.Element {
  return (
    <div className="federation-loading" role="status">
      <LoaderCircle className="federation-spin" />
      <span>
        <strong>Loading evidence adapter</strong>
        <small>Desired, reconciled, and effective state remain unknown until reported.</small>
      </span>
    </div>
  );
}

function findProbe(
  probes: FederationProbe[],
  id: string,
  aliases: readonly string[],
): FederationProbe | undefined {
  const candidates = [id, ...aliases];
  return probes.find((probe) => {
    const probeId = probe.id.toLowerCase();
    return candidates.some((candidate) => probeId.includes(candidate));
  });
}

function probeStatus(
  probe: FederationProbe | undefined,
  expected: number,
  effective: FederationEffectiveState,
  stepId: string,
): EvidenceStatus {
  if (!effective.available || !probe || probe.httpStatus === null) return "pending";
  if (effective.stale || !effective.current) return "stale";
  const result = probe.result.toLowerCase();
  if (result.includes("fail") || result.includes("error") || probe.httpStatus !== expected) {
    return "failed";
  }
  if (!["pass", "success", "verified"].some((value) => result.includes(value))) {
    return "pending";
  }
  if (stepId === "exact-grant" && probe.observedPrincipal !== CHECKOUT_PRINCIPAL) return "failed";
  return "verified";
}

function desiredStatus(state: FederationState): EvidenceStatus {
  return state.desired.available && state.desired.revision ? "verified" : "pending";
}

function reconciliationStatus(state: FederationState): EvidenceStatus {
  if (!state.reconciliation.desiredRevision) return "pending";
  if (state.reconciliation.desiredRevision !== state.desired.revision) return "stale";
  if (!state.reconciliation.reconciled) return "pending";
  return state.reconciliation.applications.length === 0 ||
    state.reconciliation.applications.some((application) => !application.matchesDesiredRevision)
    ? "stale"
    : "verified";
}

function effectiveStatus(state: FederationState): EvidenceStatus {
  if (!state.effective.available) return "pending";
  if (state.effective.stale || !state.effective.current) return "stale";
  if (state.effective.desiredRevision !== state.desired.revision) return "stale";
  const statuses = journey.map((step) =>
    probeStatus(
      findProbe(state.effective.probes, step.id, step.aliases),
      step.expected,
      state.effective,
      step.id,
    ),
  );
  if (statuses.includes("failed")) return "failed";
  if (statuses.includes("pending")) return "pending";
  return "verified";
}

function statusLabel(status: EvidenceStatus): string {
  if (status === "verified") return "Verified";
  if (status === "failed") return "Failed";
  if (status === "stale") return "Stale";
  return "Pending";
}

function shortRevision(value: string | null | undefined): string {
  if (!value) return "not reported";
  return value.length > 12 ? value.slice(0, 12) : value;
}

function formatTime(value: string | null | undefined): string {
  if (!value) return "not observed";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return new Intl.DateTimeFormat(undefined, {
    month: "short",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).format(date);
}
