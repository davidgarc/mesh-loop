export type Cluster = "east" | "west";

export type AppPayload = {
  name: string;
  owner: string;
  namespace: string;
  cluster: Cluster;
  image: string;
  port: number;
  replicas: number;
};

export type PortalApp = AppPayload & {
  id: number;
  git_path: string;
  commit_sha: string;
  created_at: string;
  updated_at: string;
};

export type AppCreateResponse = {
  app: PortalApp;
  git: {
    path: string;
    branch: string;
    commit_sha: string;
  };
  diff: string;
};

export type AppStatus = {
  app_id: number;
  argocd_app: string;
  sync_status: string;
  health_status: string;
  running: boolean;
  message: string;
};

export type CatalogApp = {
  app: PortalApp;
  status: "synced" | "pending";
  requested_access_count: number;
};

export type AccessRequest = {
  id: number;
  caller_app_id: number;
  callee_app_id: number;
  port: number;
  path: string;
  justification: string;
  status: string;
  decision_comment: string | null;
  created_at: string;
  updated_at: string;
};

export type AccessRequestPayload = {
  caller_app_id: number;
  callee_app_id: number;
  port: number;
  path: string;
  justification: string;
};

export type AccessRequestDecision = {
  comment: string;
};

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
  desiredBound: boolean;
};

export type FederationGrant = {
  id: string;
  sourceWorkloadId: string;
  destinationWorkloadId: string;
  principal: string;
  destinationSelector: { app: string };
  owner: string;
  runtimePaths: string[];
  desiredPresent: boolean;
};

export type FederationDesiredState = {
  available: boolean;
  revision: string | null;
  observedAt: string | null;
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
  desiredRevision: string | null;
  reconciled: boolean;
  observedAt: string | null;
  applications: FederationReconciliationApplication[];
};

export type FederationProbe = {
  id: string;
  result: string;
  httpStatus: number | null;
  observedPrincipal: string | null;
  sourceCluster: string | null;
  destinationCluster: string | null;
};

export type FederationEffectiveState = {
  available: boolean;
  current: boolean;
  stale: boolean;
  reason: string | null;
  evidenceRevision: string | null;
  desiredRevision: string | null;
  observedAt: string | null;
  expiresAt: string | null;
  domains: FederationDomain[];
  trustRelationships: FederationTrustRelationship[];
  grants: FederationGrant[];
  probes: FederationProbe[];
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
