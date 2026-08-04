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
const SIBLING_PRINCIPAL = "spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling";
const REQUIRED_ROUTES = [
  ["b01-a", "b02-a"],
  ["b01-a", "b02-b"],
  ["b01-b", "b02-a"],
  ["b01-b", "b02-b"],
] as const;

type EvidenceStatus = "pending" | "verified" | "stale" | "failed";

const journey = [
  {
    id: "trustless",
    number: "01",
    label: "Local roots only",
    action: "TRUST REMOVED",
    expectedResult: "FAILED",
    expectedStatus: 503,
    expectedPrincipal: null,
    expectedMarker: false,
    expectedFailureDetail: "CERTIFICATE_VERIFY_FAILED; B02 app unchanged",
    detail: "Foreign root absent. TLS cannot establish; the B02 application is not reached.",
  },
  {
    id: "trust-only",
    number: "02",
    label: "Trust bound",
    action: "DEFAULT DENY",
    expectedResult: "DENIED",
    expectedStatus: 403,
    expectedPrincipal: CHECKOUT_PRINCIPAL,
    expectedMarker: false,
    expectedFailureDetail: "B02 RBAC default-deny; app unchanged",
    detail: "Identity is authenticated across domains, but no workload allow exists.",
  },
  {
    id: "exact-grant",
    number: "03",
    label: "Exact grant",
    action: "CHECKOUT → PRICING",
    expectedResult: "ALLOWED",
    expectedStatus: 200,
    expectedPrincipal: CHECKOUT_PRINCIPAL,
    expectedMarker: true,
    expectedFailureDetail: null,
    detail: "Only the canonical B01 checkout principal may reach B02 pricing.",
  },
  {
    id: "sibling-denied",
    number: "04",
    label: "Sibling probe",
    action: "NON-GRANTED PRINCIPAL",
    expectedResult: "DENIED",
    expectedStatus: 403,
    expectedPrincipal: SIBLING_PRINCIPAL,
    expectedMarker: false,
    expectedFailureDetail: "B02 RBAC denied sibling identity",
    detail: "A sibling B01 identity stays denied; trust never widens authorization.",
  },
  {
    id: "revoked",
    number: "05",
    label: "Revoke",
    action: "LISTENER CONVERGED",
    expectedResult: "DENIED",
    expectedStatus: 403,
    expectedPrincipal: CHECKOUT_PRINCIPAL,
    expectedMarker: false,
    expectedFailureDetail: "principal absent from B02 listeners; B02 RBAC denied",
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
              {journey.map((step) => (
                <JourneyStep
                  key={step.id}
                  step={step}
                  assessment={assessStage(step, state.effective)}
                />
              ))}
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
      {!bound && (
        <p>
          {state.effective.error ||
            state.effective.reason ||
            "No current evidence is bound to this desired revision."}
        </p>
      )}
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
  assessment,
}: {
  step: (typeof journey)[number];
  assessment: StageAssessment;
}): JSX.Element {
  return (
    <li
      className={`federation-step federation-step--${assessment.status}`}
      data-testid={`stage-${step.id}`}
    >
      <div className="federation-step-number">{step.number}</div>
      <div className="federation-step-body">
        <span>{step.action}</span>
        <h4>{step.label}</h4>
        <p>{step.detail}</p>
        <div className="federation-step-meta">
          <span>B01-A / B01-B</span>
          <ArrowRight />
          <span>B02-A / B02-B</span>
        </div>
      </div>
      <div className="federation-http">
        <span>EXPECTED</span>
        <em>{step.expectedResult}</em>
        <strong>{step.expectedStatus}</strong>
        <small>
          observed {assessment.summary} · {statusLabel(assessment.status)}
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

type StageAssessment = {
  status: EvidenceStatus;
  summary: string;
};

function assessStage(
  step: (typeof journey)[number],
  effective: FederationEffectiveState,
): StageAssessment {
  if (!effective.available) return { status: "pending", summary: "0/4 routes" };
  if (effective.stale || !effective.current) return { status: "stale", summary: "stale evidence" };

  const expectedIds = new Set(
    REQUIRED_ROUTES.map(([source, destination]) => `${step.id}-${source}-${destination}`),
  );
  const stageProbes = effective.probes.filter((probe) => probe.id.startsWith(`${step.id}-`));
  const unexpected = stageProbes.some((probe) => !expectedIds.has(probe.id));
  const stageRevisions = new Set(stageProbes.map((probe) => probe.desiredRevision));
  let matched = 0;
  let missing = 0;
  let mismatched = unexpected || stageRevisions.size > 1;

  for (const [source, destination] of REQUIRED_ROUTES) {
    const id = `${step.id}-${source}-${destination}`;
    const rows = stageProbes.filter((probe) => probe.id === id);
    if (rows.length === 0) {
      missing += 1;
      continue;
    }
    if (rows.length !== 1 || !probeMatches(rows[0], step, effective, source, destination)) {
      mismatched = true;
      continue;
    }
    matched += 1;
  }

  if (mismatched) return { status: "failed", summary: `${matched}/4 matched` };
  if (missing > 0) return { status: "pending", summary: `${matched}/4 matched` };
  return {
    status: "verified",
    summary: `4 × ${step.expectedResult} / ${step.expectedStatus}`,
  };
}

function probeMatches(
  probe: FederationProbe,
  step: (typeof journey)[number],
  effective: FederationEffectiveState,
  source: string,
  destination: string,
): boolean {
  return (
    probe.result === step.expectedResult &&
    probe.httpStatus === step.expectedStatus &&
    probe.sourceCluster === source &&
    probe.destinationCluster === destination &&
    /^[0-9a-f]{40}$/.test(probe.desiredRevision) &&
    probe.evidenceRevision === `p6-${probe.id}-${probe.desiredRevision.slice(0, 12)}` &&
    probe.observedPrincipal === step.expectedPrincipal &&
    probe.destinationMarker === (step.expectedMarker ? destination : null) &&
    probe.failureDetail === step.expectedFailureDetail
  );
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
  const statuses = journey.map((step) => assessStage(step, state.effective).status);
  if (statuses.includes("failed")) return "failed";
  if (statuses.includes("pending")) return "pending";
  if (!revisionMatrixMatches(state.effective)) return "failed";
  return "verified";
}

function revisionMatrixMatches(effective: FederationEffectiveState): boolean {
  const revisionFor = (stageId: string): string | null => {
    const revisions = new Set(
      effective.probes
        .filter((probe) => probe.id.startsWith(`${stageId}-`))
        .map((probe) => probe.desiredRevision),
    );
    return revisions.size === 1 ? [...revisions][0] : null;
  };
  const trustless = revisionFor("trustless");
  const trustOnly = revisionFor("trust-only");
  const grant = revisionFor("exact-grant");
  const sibling = revisionFor("sibling-denied");
  const revoked = revisionFor("revoked");
  if (!trustless || !trustOnly || !grant || !sibling || !revoked) return false;
  return (
    grant === sibling &&
    new Set([trustless, trustOnly, grant, revoked]).size === 4 &&
    revoked === effective.desiredRevision &&
    effective.evidenceRevision === `p6-revoked-${revoked.slice(0, 12)}`
  );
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
