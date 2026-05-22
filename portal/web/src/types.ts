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
  required_scopes: string;
  audiences: string;
  methods: string;
  token_mode: "none" | "user-jwt" | "github-actions" | string;
  propagate_user_token: boolean;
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
  required_scopes: string;
  audiences: string;
  methods: string;
  token_mode: "none" | "user-jwt" | "github-actions";
  propagate_user_token: boolean;
  justification: string;
};

export type AccessRequestDecision = {
  comment: string;
};
