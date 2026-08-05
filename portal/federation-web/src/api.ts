import type { FederationState } from "./types";

export async function getFederationState(): Promise<FederationState> {
  const response = await fetch("/api/federation/state", {
    headers: { Accept: "application/json" },
  });

  if (!response.ok) {
    const body = await response.text();
    throw new Error(extractErrorMessage(body, response.status));
  }

  return (await response.json()) as FederationState;
}

function extractErrorMessage(body: string, status: number): string {
  if (!body) return `request failed: ${status}`;
  try {
    const payload = JSON.parse(body) as { detail?: unknown };
    if (typeof payload.detail === "string") return payload.detail;
  } catch {
    return body;
  }
  return body;
}
