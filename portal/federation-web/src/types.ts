export type FederationDomain = {
  id: string;
  displayName: string;
  trustDomain: string;
  clusters: string[];
  owner: string;
};

export type FederationWorkload = {
  id: string;
  domainId: string;
  name: string;
  namespace: string;
  serviceAccount: string;
  spiffeId: string;
  clusters: string[];
  owner: string;
  serviceHosts: string[];
};

export type FederationTrustRelationship = {
  id: string;
  validatorDomainId: string;
  subjectDomainId: string;
  owner: string;
  runtimePaths: string[];
  desiredBound: boolean | null;
  desiredState: "PRESENT" | "ABSENT" | "DRIFTED" | "UNAVAILABLE";
};

export type FederationGrant = {
  id: string;
  sourceWorkloadId: string;
  destinationWorkloadId: string;
  principal: string;
  destinationSelector: { app: string };
  owner: string;
  runtimePaths: string[];
  desiredPresent: boolean | null;
  desiredState: "PRESENT" | "ABSENT" | "DRIFTED" | "UNAVAILABLE";
};

export type FederationDesiredState = {
  available: boolean;
  revision: string | null;
  observedAt: string;
  error: string | null;
};

export type FederationReconciliationApplication = {
  name: string;
  cluster: string;
  revision: string | null;
  syncStatus: string;
  healthStatus: string;
  matchesDesiredRevision: boolean;
};

export type FederationReconciliationState = {
  available: boolean;
  desiredRevision: string | null;
  reconciled: boolean;
  observedAt: string;
  applications: FederationReconciliationApplication[];
  error: string | null;
};

export type FederationProbe = {
  id: string;
  desiredRevision: string;
  evidenceRevision: string;
  result: "ALLOWED" | "DENIED" | "UNROUTABLE" | "FAILED";
  httpStatus: number | null;
  observedPrincipal: string | null;
  sourceCluster: string;
  destinationCluster: string;
  destinationMarker: string | null;
  failureDetail: string | null;
};

export type FederationEffectiveState = {
  available: boolean;
  current: boolean;
  stale: boolean;
  reason: "CURRENT" | "ABSENT" | "STALE" | "REVISION_MISMATCH" | "DESIRED_UNAVAILABLE" | "INVALID";
  evidenceRevision: string | null;
  desiredRevision: string | null;
  observedAt: string | null;
  expiresAt: string | null;
  domains: FederationDomain[];
  trustRelationships: FederationTrustRelationship[];
  grants: FederationGrant[];
  probes: FederationProbe[];
  error: string | null;
};

export type FederationState = {
  topologyRevision: string;
  observedAt: string | null;
  domains: FederationDomain[];
  workloads: FederationWorkload[];
  trustRelationships: FederationTrustRelationship[];
  grants: FederationGrant[];
  desired: FederationDesiredState;
  reconciliation: FederationReconciliationState;
  effective: FederationEffectiveState;
};
