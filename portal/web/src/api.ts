import type {
  AccessRequest,
  AccessRequestDecision,
  AccessRequestPayload,
  AppCreateResponse,
  AppPayload,
  AppStatus,
  CatalogApp,
  PortalApp,
} from "./types";

const API_PREFIX = "/api";

async function request<T>(
  path: string,
  persona: string,
  options: RequestInit = {},
): Promise<T> {
  const response = await fetch(`${API_PREFIX}${path}`, {
    ...options,
    headers: {
      "Content-Type": "application/json",
      "X-Persona": persona,
      ...options.headers,
    },
  });

  if (!response.ok) {
    const body = await response.text();
    throw new Error(body || `request failed: ${response.status}`);
  }

  return (await response.json()) as T;
}

export function listApps(persona: string): Promise<PortalApp[]> {
  return request<PortalApp[]>("/apps", persona);
}

export function createApp(persona: string, payload: AppPayload): Promise<AppCreateResponse> {
  return request<AppCreateResponse>("/apps", persona, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export function getAppStatus(persona: string, appId: number): Promise<AppStatus> {
  return request<AppStatus>(`/apps/${appId}/status`, persona);
}

export function listCatalog(persona: string): Promise<CatalogApp[]> {
  return request<CatalogApp[]>("/catalog", persona);
}

export function listAccessRequests(persona: string): Promise<AccessRequest[]> {
  return request<AccessRequest[]>("/access-requests", persona);
}

export function createAccessRequest(
  persona: string,
  payload: AccessRequestPayload,
): Promise<AccessRequest> {
  return request<AccessRequest>("/access-requests", persona, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export function approveAccessRequest(
  persona: string,
  requestId: number,
  payload: AccessRequestDecision,
): Promise<AccessRequest> {
  return request<AccessRequest>(`/access-requests/${requestId}/approve`, persona, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export function denyAccessRequest(
  persona: string,
  requestId: number,
  payload: AccessRequestDecision,
): Promise<AccessRequest> {
  return request<AccessRequest>(`/access-requests/${requestId}/deny`, persona, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export function revokeAccessRequest(
  persona: string,
  requestId: number,
  payload: AccessRequestDecision,
): Promise<AccessRequest> {
  return request<AccessRequest>(`/access-requests/${requestId}/revoke`, persona, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}
