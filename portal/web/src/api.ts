import type {
  AccessRequest,
  AccessRequestDecision,
  AccessRequestPayload,
  AppCreateResponse,
  AppPayload,
  AppStatus,
  CatalogApp,
  FederationState,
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
    throw new Error(extractErrorMessage(body, response.status));
  }

  return (await response.json()) as T;
}

function extractErrorMessage(body: string, status: number): string {
  if (!body) {
    return `request failed: ${status}`;
  }

  try {
    const payload = JSON.parse(body) as { detail?: unknown };
    if (typeof payload.detail === "string") {
      return payload.detail;
    }
    if (Array.isArray(payload.detail)) {
      return payload.detail
        .map((item) => {
          if (typeof item === "string") {
            return item;
          }
          if (typeof item === "object" && item !== null && "msg" in item) {
            return String(item.msg);
          }
          return JSON.stringify(item);
        })
        .join("; ");
    }
  } catch {
    return body;
  }

  return body;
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

export function getFederationState(persona: string): Promise<FederationState> {
  return request<FederationState>("/federation/state", persona);
}
