import {
  QueryClient,
  QueryClientProvider,
  useMutation,
  useQuery,
  useQueryClient,
} from "@tanstack/react-query";
import {
  Activity,
  Ban,
  Boxes,
  CheckCircle2,
  GitBranch,
  Inbox,
  LayoutGrid,
  RadioTower,
  RotateCcw,
  Send,
  ShieldCheck,
  Sparkles,
} from "lucide-react";
import type { ButtonHTMLAttributes, FormEvent, ReactNode } from "react";
import { useEffect, useState } from "react";

import {
  approveAccessRequest,
  createApp,
  createAccessRequest,
  denyAccessRequest,
  getAppStatus,
  listAccessRequests,
  listApps,
  listCatalog,
  revokeAccessRequest,
} from "./api";
import { Badge } from "./components/ui/badge";
import { Button } from "./components/ui/button";
import { Card } from "./components/ui/card";
import { Input, Label, Select, Textarea } from "./components/ui/form";
import type {
  AccessRequest,
  AccessRequestPayload,
  AppCreateResponse,
  AppPayload,
  AppStatus,
  Cluster,
  PortalApp,
} from "./types";

const personas = ["team-commerce", "team-pricing", "team-platform", "team-fulfillment"];
const demoImages = [
  "mesh-loop/checkout:0.1.0",
  "mesh-loop/pricing:0.1.0",
  "mesh-loop/inventory:0.1.0",
];
type Screen = "apps" | "requests" | "catalog";

const initialPayload: AppPayload = {
  name: "loyalty",
  owner: "team-commerce",
  namespace: "loyalty",
  cluster: "east",
  image: "mesh-loop/checkout:0.1.0",
  port: 8080,
  replicas: 1,
};

export function App(): JSX.Element {
  const [persona, setPersona] = useState(personas[0]);
  const [screen, setScreen] = useState<Screen>("apps");
  const [requestDraft, setRequestDraft] = useState<Partial<AccessRequestPayload>>({});

  return (
    <QueryClientProviderShell>
      <div className="min-h-screen px-4 py-5 sm:px-6 lg:px-10">
        <div className="mx-auto max-w-7xl">
          <Header persona={persona} onPersonaChange={setPersona} />
          <nav className="mb-8 mt-8 flex flex-wrap gap-3" aria-label="Portal screens">
            <NavButton active={screen === "apps"} onClick={() => setScreen("apps")}>
              <LayoutGrid className="h-4 w-4" />
              Apps
            </NavButton>
            <NavButton active={screen === "requests"} onClick={() => setScreen("requests")}>
              <Inbox className="h-4 w-4" />
              Access Requests
            </NavButton>
            <NavButton active={screen === "catalog"} onClick={() => setScreen("catalog")}>
              <Boxes className="h-4 w-4" />
              Catalog
            </NavButton>
          </nav>

          {screen === "apps" && <AppsScreen persona={persona} />}
          {screen === "requests" && <RequestsScreen persona={persona} draft={requestDraft} />}
          {screen === "catalog" && (
            <CatalogScreen
              persona={persona}
              onRequestAccess={(callerAppId) => {
                setRequestDraft({ caller_app_id: callerAppId });
                setScreen("requests");
              }}
            />
          )}
        </div>
      </div>
    </QueryClientProviderShell>
  );
}

function QueryClientProviderShell({ children }: { children: ReactNode }): JSX.Element {
  const [queryClient] = useState(() => new QueryClient());
  return <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>;
}

function Header({
  persona,
  onPersonaChange,
}: {
  persona: string;
  onPersonaChange: (persona: string) => void;
}): JSX.Element {
  return (
    <header className="grid gap-5 rounded-[2.5rem] border border-white/60 bg-white/55 p-6 shadow-panel backdrop-blur-xl lg:grid-cols-[1fr_auto] lg:items-center">
      <div>
        <div className="mb-3 inline-flex items-center gap-2 rounded-full bg-slate-950 px-4 py-1.5 text-xs font-black uppercase tracking-[0.24em] text-amber-100">
          <Sparkles className="h-3.5 w-3.5" />
          Ambient GitOps portal
        </div>
        <h1 className="max-w-4xl text-4xl font-black tracking-[-0.06em] text-slate-950 sm:text-6xl">
          Onboard apps without breaking the mesh.
        </h1>
        <p className="mt-4 max-w-2xl text-base font-medium leading-7 text-slate-600">
          Commit Kubernetes manifests to local Gitea, let Argo CD reconcile them, and keep
          access grants reviewable before traffic is allowed through the mesh.
        </p>
      </div>
      <div className="min-w-64 rounded-[1.7rem] border border-slate-200 bg-white/80 p-4">
        <Label htmlFor="persona">Acting as</Label>
        <Select
          id="persona"
          aria-label="Acting as"
          value={persona}
          onChange={(event) => onPersonaChange(event.target.value)}
          className="mt-2"
        >
          {personas.map((option) => (
            <option key={option} value={option}>
              {option}
            </option>
          ))}
        </Select>
      </div>
    </header>
  );
}

function NavButton({
  active,
  className,
  ...props
}: ButtonHTMLAttributes<HTMLButtonElement> & { active: boolean }): JSX.Element {
  return (
    <button
      className={`inline-flex items-center gap-2 rounded-full px-5 py-3 text-sm font-black transition ${
        active
          ? "bg-slate-950 text-white shadow-panel"
          : "border border-white/70 bg-white/55 text-slate-700 hover:bg-white"
      } ${className ?? ""}`}
      {...props}
    />
  );
}

function AppsScreen({ persona }: { persona: string }): JSX.Element {
  const [payload, setPayload] = useState<AppPayload>(initialPayload);
  const [result, setResult] = useState<AppCreateResponse | null>(null);
  const queryClient = useQueryClient();
  const appsQuery = useQuery({
    queryKey: ["apps", persona],
    queryFn: () => listApps(persona),
  });
  const statusQuery = useQuery({
    queryKey: ["app-status", persona, result?.app.id],
    queryFn: () => getAppStatus(persona, result!.app.id),
    enabled: result !== null,
    refetchInterval: (query) => (query.state.data?.running ? false : 5_000),
  });
  const mutation = useMutation({
    mutationFn: () => createApp(persona, payload),
    onSuccess: async (response) => {
      setResult(response);
      await queryClient.invalidateQueries({ queryKey: ["apps"] });
      await queryClient.invalidateQueries({ queryKey: ["catalog"] });
    },
  });

  function updatePayload<K extends keyof AppPayload>(key: K, value: AppPayload[K]): void {
    setPayload((current) => ({
      ...current,
      [key]: value,
      ...(key === "name" ? { namespace: String(value) } : {}),
    }));
  }

  function submit(event: FormEvent<HTMLFormElement>): void {
    event.preventDefault();
    mutation.mutate();
  }

  return (
    <main className="grid gap-6 xl:grid-cols-[1.05fr_0.95fr]">
      <Card>
        <div className="mb-6 flex items-start justify-between gap-4">
          <div>
            <Badge>FR-2 onboarding</Badge>
            <h2 className="mt-3 text-3xl font-black tracking-[-0.04em]">Create an app</h2>
            <p className="mt-2 text-sm leading-6 text-slate-600">
              The portal writes an ambient Namespace, Deployment, and Service to runtime Git.
            </p>
          </div>
          <GitBranch className="h-8 w-8 text-teal-600" />
        </div>

        <form className="grid gap-4 sm:grid-cols-2" onSubmit={submit}>
          <Field label="Name" htmlFor="name">
            <Input
              id="name"
              name="name"
              value={payload.name}
              onChange={(event) => updatePayload("name", event.target.value)}
              required
            />
          </Field>
          <Field label="Owner" htmlFor="owner">
            <Input
              id="owner"
              name="owner"
              value={payload.owner}
              onChange={(event) => updatePayload("owner", event.target.value)}
              required
            />
          </Field>
          <Field label="Namespace" htmlFor="namespace">
            <Input
              id="namespace"
              name="namespace"
              value={payload.namespace}
              onChange={(event) => updatePayload("namespace", event.target.value)}
              required
            />
          </Field>
          <Field label="Cluster" htmlFor="cluster">
            <Select
              id="cluster"
              name="cluster"
              value={payload.cluster}
              onChange={(event) => updatePayload("cluster", event.target.value as Cluster)}
            >
              <option value="east">east</option>
              <option value="west">west</option>
            </Select>
          </Field>
          <Field label="Image" htmlFor="image" className="sm:col-span-2">
            <Input
              id="image"
              name="image"
              list="demo-images"
              value={payload.image}
              onChange={(event) => updatePayload("image", event.target.value)}
              required
            />
            <datalist id="demo-images">
              {demoImages.map((image) => (
                <option key={image} value={image} />
              ))}
            </datalist>
            <p className="mt-2 text-xs font-semibold text-slate-500">
              Demo images are loaded into both workload clusters during make up.
            </p>
          </Field>
          <Field label="Port" htmlFor="port">
            <Input
              id="port"
              name="port"
              type="number"
              min="1"
              max="65535"
              value={payload.port}
              onChange={(event) => updatePayload("port", Number(event.target.value))}
              required
            />
          </Field>
          <Field label="Replicas" htmlFor="replicas">
            <Input
              id="replicas"
              name="replicas"
              type="number"
              min="1"
              max="10"
              value={payload.replicas}
              onChange={(event) => updatePayload("replicas", Number(event.target.value))}
              required
            />
          </Field>
          <div className="sm:col-span-2">
            <Button type="submit" disabled={mutation.isPending} data-testid="submit-app">
              <Send className="mr-2 h-4 w-4" />
              {mutation.isPending ? "Committing..." : "Commit app manifest"}
            </Button>
          </div>
        </form>
        {mutation.error && (
          <p className="mt-5 rounded-2xl bg-red-100 p-4 text-sm font-semibold text-red-700">
            {(mutation.error as Error).message}
          </p>
        )}
      </Card>

      <div className="grid gap-6">
        <StatusPanel result={result} status={statusQuery.data} loading={statusQuery.isFetching} />
        <Card>
          <div className="mb-4 flex items-center justify-between">
            <h3 className="text-lg font-black">Recently onboarded</h3>
            <Badge>{appsQuery.data?.length ?? 0} apps</Badge>
          </div>
          <div className="space-y-3" data-testid="apps-list">
            {(appsQuery.data ?? []).slice(0, 6).map((app) => (
              <AppRow key={`${app.cluster}-${app.id}`} app={app} />
            ))}
          </div>
        </Card>
      </div>
    </main>
  );
}

function StatusPanel({
  result,
  status,
  loading,
}: {
  result: AppCreateResponse | null;
  status?: AppStatus;
  loading: boolean;
}): JSX.Element {
  if (!result) {
    return (
      <Card className="overflow-hidden bg-slate-950 text-white">
        <div className="flex items-center gap-3">
          <RadioTower className="h-6 w-6 text-amber-200" />
          <h3 className="text-xl font-black">Sync watch</h3>
        </div>
        <p className="mt-4 text-sm leading-6 text-slate-300">
          Submit an app to see the committed diff and Argo CD status poll here.
        </p>
      </Card>
    );
  }

  const running = status?.running ?? false;
  return (
    <Card className="overflow-hidden">
      <div className="mb-4 flex items-center justify-between">
        <div>
          <h3 className="text-xl font-black">{result.app.name}</h3>
          <p className="text-sm font-medium text-slate-500">{result.git.path}</p>
        </div>
        <Badge tone={running ? "good" : "warn"} data-testid="sync-status">
          {running ? "Running" : loading ? "Polling" : status?.health_status ?? "Pending"}
        </Badge>
      </div>
      <div className="grid gap-3 sm:grid-cols-3">
        <Metric label="Sync" value={status?.sync_status ?? "Pending"} />
        <Metric label="Health" value={status?.health_status ?? "Pending"} />
        <Metric label="Argo app" value={status?.argocd_app ?? `app-${result.app.cluster}-${result.app.name}`} />
      </div>
      {status?.message && (
        <p className="mt-4 rounded-2xl bg-slate-100 p-4 text-sm font-semibold text-slate-600">
          {status.message}
        </p>
      )}
      <pre className="mt-5 max-h-72 overflow-auto rounded-3xl bg-slate-950 p-4 text-xs leading-5 text-emerald-100">
        {result.diff}
      </pre>
    </Card>
  );
}

function CatalogScreen({
  persona,
  onRequestAccess,
}: {
  persona: string;
  onRequestAccess: (callerAppId: number) => void;
}): JSX.Element {
  const queryClient = useQueryClient();
  const catalogQuery = useQuery({
    queryKey: ["catalog", persona],
    queryFn: () => listCatalog(persona),
    refetchInterval: 10_000,
  });
  const requestsQuery = useQuery({
    queryKey: ["access-requests", persona, "catalog"],
    queryFn: () => listAccessRequests(persona),
    refetchInterval: 10_000,
  });
  const revokeMutation = useMutation({
    mutationFn: ({ id, comment }: { id: number; comment: string }) =>
      revokeAccessRequest(persona, id, { comment }),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ["access-requests"] });
      await queryClient.invalidateQueries({ queryKey: ["catalog"] });
    },
  });
  const [selectedId, setSelectedId] = useState<number | null>(null);
  const selected =
    catalogQuery.data?.find((item) => item.app.id === selectedId) ?? catalogQuery.data?.[0];
  const appById = new Map((catalogQuery.data ?? []).map((item) => [item.app.id, item.app]));
  const grants = (requestsQuery.data ?? []).filter(
    (request) => request.callee_app_id === selected?.app.id && request.status === "APPROVED",
  );

  return (
    <main className="grid gap-6 lg:grid-cols-[0.9fr_1.1fr]">
      <Card>
        <Badge>FR-3 catalog</Badge>
        <h2 className="mt-3 text-3xl font-black tracking-[-0.04em]">Mesh catalog</h2>
        <div className="mt-6 space-y-3" data-testid="catalog-list">
          {(catalogQuery.data ?? []).map((item) => (
            <button
              key={item.app.id}
              className="w-full rounded-3xl border border-slate-200 bg-white/75 p-4 text-left transition hover:-translate-y-0.5 hover:bg-white"
              onClick={() => setSelectedId(item.app.id)}
            >
              <div className="flex items-center justify-between">
                <span className="font-black">{item.app.name}</span>
                <Badge tone={item.status === "synced" ? "good" : "warn"}>{item.status}</Badge>
              </div>
              <p className="mt-1 text-sm font-medium text-slate-500">
                {item.app.owner} · {item.app.cluster}
              </p>
            </button>
          ))}
        </div>
      </Card>
      <Card>
        {selected ? (
          <>
            <div className="flex items-start justify-between">
              <div>
                <Badge>{selected.app.cluster}</Badge>
                <h3 className="mt-3 text-3xl font-black tracking-[-0.04em]">{selected.app.name}</h3>
              </div>
              <ShieldCheck className="h-9 w-9 text-teal-600" />
            </div>
            <div className="mt-6 grid gap-3 sm:grid-cols-2">
              <Metric label="Endpoint" value={`${selected.app.name}.${selected.app.namespace}.svc:${selected.app.port}`} />
              <Metric label="Owner" value={selected.app.owner} />
              <Metric label="Namespace" value={selected.app.namespace} />
              <Metric label="Access requests" value={String(selected.requested_access_count)} />
            </div>
            <div className="mt-6 rounded-3xl border border-slate-200 bg-white/70 p-4">
              <div className="flex items-center justify-between">
                <h4 className="font-black">Current grants</h4>
                <Badge>{grants.length} active</Badge>
              </div>
              <div className="mt-4 space-y-3">
                {grants.length === 0 ? (
                  <p className="text-sm font-semibold text-slate-500">
                    No approved callers yet.
                  </p>
                ) : (
                  grants.map((grant) => {
                    const caller = appById.get(grant.caller_app_id);
                    return (
                      <div
                        key={grant.id}
                        className="flex flex-wrap items-center justify-between gap-3 rounded-2xl bg-slate-100 p-3"
                      >
                        <div>
                          <p className="font-black">
                            {caller?.name ?? `app-${grant.caller_app_id}`}
                          </p>
                          <p className="text-sm font-semibold text-slate-500">
                            {grant.path} on {grant.port}
                          </p>
                        </div>
                        <Button
                          type="button"
                          variant="secondary"
                          onClick={() =>
                            revokeMutation.mutate({
                              id: grant.id,
                              comment: `Revoked by ${persona} from catalog`,
                            })
                          }
                          disabled={revokeMutation.isPending}
                        >
                          <RotateCcw className="mr-2 h-4 w-4" />
                          Revoke
                        </Button>
                      </div>
                    );
                  })
                )}
              </div>
            </div>
            <div className="mt-6 flex flex-wrap gap-3">
              <Button type="button" onClick={() => onRequestAccess(selected.app.id)}>
                Request access to another app
              </Button>
              <a
                className="inline-flex rounded-full bg-slate-950 px-5 py-3 text-sm font-black text-white"
                href={`http://kiali.mesh.local/kiali/console/namespaces/${selected.app.namespace}`}
              >
                Open Kiali topology
              </a>
            </div>
            {revokeMutation.error && (
              <p className="mt-4 rounded-2xl bg-red-100 p-4 text-sm font-semibold text-red-700">
                {(revokeMutation.error as Error).message}
              </p>
            )}
          </>
        ) : (
          <p>No catalog entries yet.</p>
        )}
      </Card>
    </main>
  );
}

function RequestsScreen({
  persona,
  draft,
}: {
  persona: string;
  draft: Partial<AccessRequestPayload>;
}): JSX.Element {
  const [payload, setPayload] = useState<AccessRequestPayload>({
    caller_app_id: 0,
    callee_app_id: 0,
    port: 8080,
    path: "/whoami",
    justification: "Checkout needs pricing for order totals.",
  });
  const [decisionComments, setDecisionComments] = useState<Record<number, string>>({});
  const queryClient = useQueryClient();
  const appsQuery = useQuery({
    queryKey: ["apps", persona, "requests"],
    queryFn: () => listApps(persona),
  });
  const requestsQuery = useQuery({
    queryKey: ["access-requests", persona],
    queryFn: () => listAccessRequests(persona),
    refetchInterval: 10_000,
  });
  const apps = appsQuery.data ?? [];
  const appById = new Map(apps.map((app) => [app.id, app]));
  const createMutation = useMutation({
    mutationFn: () => createAccessRequest(persona, payload),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ["access-requests"] });
      await queryClient.invalidateQueries({ queryKey: ["catalog"] });
    },
  });
  const approveMutation = useMutation({
    mutationFn: ({ id, comment }: { id: number; comment: string }) =>
      approveAccessRequest(persona, id, { comment }),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ["access-requests"] });
      await queryClient.invalidateQueries({ queryKey: ["catalog"] });
    },
  });
  const denyMutation = useMutation({
    mutationFn: ({ id, comment }: { id: number; comment: string }) =>
      denyAccessRequest(persona, id, { comment }),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ["access-requests"] });
      await queryClient.invalidateQueries({ queryKey: ["catalog"] });
    },
  });
  const revokeMutation = useMutation({
    mutationFn: ({ id, comment }: { id: number; comment: string }) =>
      revokeAccessRequest(persona, id, { comment }),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ["access-requests"] });
      await queryClient.invalidateQueries({ queryKey: ["catalog"] });
    },
  });

  useEffect(() => {
    if (apps.length === 0 || payload.caller_app_id !== 0 || payload.callee_app_id !== 0) {
      return;
    }

    const checkout = apps.find((app) => app.cluster === "east" && app.name === "checkout");
    const pricing = apps.find((app) => app.cluster === "east" && app.name === "pricing");
    setPayload((current) => ({
      ...current,
      caller_app_id: checkout?.id ?? apps[0].id,
      callee_app_id: pricing?.id ?? apps.find((app) => app.id !== apps[0].id)?.id ?? apps[0].id,
    }));
  }, [apps, payload.caller_app_id, payload.callee_app_id]);

  useEffect(() => {
    if (!draft.caller_app_id && !draft.callee_app_id) {
      return;
    }

    setPayload((current) => {
      const next = { ...current, ...draft };
      if (next.caller_app_id === next.callee_app_id) {
        const replacement = apps.find((app) => app.id !== next.caller_app_id);
        if (replacement) {
          next.callee_app_id = replacement.id;
        }
      }
      return next;
    });
  }, [apps, draft]);

  function updatePayload<K extends keyof AccessRequestPayload>(
    key: K,
    value: AccessRequestPayload[K],
  ): void {
    setPayload((current) => ({ ...current, [key]: value }));
  }

  function submit(event: FormEvent<HTMLFormElement>): void {
    event.preventDefault();
    createMutation.mutate();
  }

  function commentFor(request: AccessRequest, fallback: string): string {
    return decisionComments[request.id] ?? fallback;
  }

  function updateDecisionComment(requestId: number, comment: string): void {
    setDecisionComments((current) => ({ ...current, [requestId]: comment }));
  }

  return (
    <main className="grid gap-6 lg:grid-cols-[0.8fr_1.2fr]">
      <Card className="bg-slate-950 text-white">
        <Badge className="bg-emerald-100 text-emerald-800">FR-4 access flow</Badge>
        <h2 className="mt-3 text-3xl font-black tracking-[-0.04em]">Access Requests</h2>
        <p className="mt-3 text-sm leading-6 text-slate-300">
          Submit a request, approve it from the inbox, and the portal commits an
          AuthorizationPolicy into the mesh-policies GitOps tree.
        </p>
        <form className="mt-6 grid gap-3" onSubmit={submit}>
          <Field label="Caller app" htmlFor="caller-app">
            <Select
              id="caller-app"
              value={payload.caller_app_id || ""}
              onChange={(event) => updatePayload("caller_app_id", Number(event.target.value))}
              required
            >
              <option value="" disabled>
                Choose caller
              </option>
              {apps.map((app) => (
                <option key={`caller-${app.id}`} value={app.id}>
                  {app.name} ({app.cluster})
                </option>
              ))}
            </Select>
          </Field>
          <Field label="Callee app" htmlFor="callee-app">
            <Select
              id="callee-app"
              value={payload.callee_app_id || ""}
              onChange={(event) => updatePayload("callee_app_id", Number(event.target.value))}
              required
            >
              <option value="" disabled>
                Choose callee
              </option>
              {apps.map((app) => (
                <option key={`callee-${app.id}`} value={app.id}>
                  {app.name} ({app.cluster})
                </option>
              ))}
            </Select>
          </Field>
          <div className="grid gap-3 sm:grid-cols-2">
            <Field label="Port" htmlFor="access-port">
              <Input
                id="access-port"
                type="number"
                min="1"
                max="65535"
                value={payload.port}
                onChange={(event) => updatePayload("port", Number(event.target.value))}
                required
              />
            </Field>
            <Field label="Path" htmlFor="access-path">
              <Input
                id="access-path"
                value={payload.path}
                onChange={(event) => updatePayload("path", event.target.value)}
                required
              />
            </Field>
          </div>
          <Field label="Justification" htmlFor="access-justification">
            <Textarea
              id="access-justification"
              value={payload.justification}
              onChange={(event) => updatePayload("justification", event.target.value)}
              required
            />
          </Field>
          <Button
            type="submit"
            disabled={createMutation.isPending || payload.caller_app_id === payload.callee_app_id}
            data-testid="submit-access-request"
          >
            <Send className="mr-2 h-4 w-4" />
            {createMutation.isPending ? "Submitting..." : "Submit request"}
          </Button>
        </form>
        {createMutation.error && (
          <p className="mt-4 rounded-2xl bg-red-100 p-4 text-sm font-semibold text-red-700">
            {(createMutation.error as Error).message}
          </p>
        )}
      </Card>
      <Card>
        <h3 className="text-xl font-black">Inbox</h3>
        <div className="mt-5 space-y-3" data-testid="requests-list">
          {(requestsQuery.data ?? []).length === 0 ? (
            <p className="rounded-3xl border border-dashed border-slate-300 p-6 text-sm font-semibold text-slate-500">
              No requests yet.
            </p>
          ) : (
            requestsQuery.data?.map((request) => {
              const caller = appById.get(request.caller_app_id);
              const callee = appById.get(request.callee_app_id);
              const approvalComment = commentFor(request, `Approved by ${persona}`);
              const denyComment = commentFor(request, `Denied by ${persona}`);
              const revokeComment = commentFor(request, `Revoked by ${persona}`);
              return (
                <div
                  key={request.id}
                  className="rounded-3xl border border-slate-200 bg-white/75 p-4"
                  data-testid="request-row"
                >
                <div className="flex items-center justify-between">
                  <span className="font-black">
                    {caller?.name ?? `app-${request.caller_app_id}`} to{" "}
                    {callee?.name ?? `app-${request.callee_app_id}`}
                  </span>
                  <Badge tone={request.status === "APPROVED" ? "good" : "warn"}>
                    {request.status}
                  </Badge>
                </div>
                <p className="mt-2 text-sm font-semibold text-slate-500">
                  Request #{request.id} · {request.path} on {request.port}
                </p>
                <p className="mt-2 text-sm text-slate-600">{request.justification}</p>
                {request.decision_comment && (
                  <p className="mt-2 rounded-2xl bg-slate-100 p-3 text-sm font-semibold text-slate-600">
                    {request.decision_comment}
                  </p>
                )}
                <div className="mt-4 grid gap-3 lg:grid-cols-[1fr_auto]">
                  <Input
                    aria-label={`Decision comment for request ${request.id}`}
                    value={decisionComments[request.id] ?? ""}
                    placeholder={
                      request.status === "APPROVED"
                        ? "Revocation comment"
                        : "Approval or denial comment"
                    }
                    onChange={(event) => updateDecisionComment(request.id, event.target.value)}
                  />
                  <div className="flex flex-wrap gap-2">
                    {request.status === "PENDING" && (
                      <>
                        <Button
                          type="button"
                          onClick={() =>
                            approveMutation.mutate({
                              id: request.id,
                              comment: approvalComment,
                            })
                          }
                          disabled={approveMutation.isPending}
                        >
                          <CheckCircle2 className="mr-2 h-4 w-4" />
                          Approve
                        </Button>
                        <Button
                          type="button"
                          variant="secondary"
                          onClick={() =>
                            denyMutation.mutate({
                              id: request.id,
                              comment: denyComment,
                            })
                          }
                          disabled={denyMutation.isPending}
                        >
                          <Ban className="mr-2 h-4 w-4" />
                          Deny
                        </Button>
                      </>
                    )}
                    {request.status === "APPROVED" && (
                      <Button
                        type="button"
                        variant="secondary"
                        onClick={() =>
                          revokeMutation.mutate({
                            id: request.id,
                            comment: revokeComment,
                          })
                        }
                        disabled={revokeMutation.isPending}
                      >
                        <RotateCcw className="mr-2 h-4 w-4" />
                        Revoke
                      </Button>
                    )}
                  </div>
                </div>
              </div>
              );
            })
          )}
        </div>
        {(approveMutation.error || denyMutation.error || revokeMutation.error) && (
          <p className="mt-4 rounded-2xl bg-red-100 p-4 text-sm font-semibold text-red-700">
            {(
              (approveMutation.error || denyMutation.error || revokeMutation.error) as Error
            ).message}
          </p>
        )}
      </Card>
    </main>
  );
}

function Field({
  label,
  htmlFor,
  className,
  children,
}: {
  label: string;
  htmlFor?: string;
  className?: string;
  children: ReactNode;
}): JSX.Element {
  return (
    <div className={className}>
      <Label htmlFor={htmlFor}>{label}</Label>
      <div className="mt-2">{children}</div>
    </div>
  );
}

function Metric({ label, value }: { label: string; value: string }): JSX.Element {
  return (
    <div className="rounded-3xl border border-slate-200 bg-white/70 p-4">
      <p className="text-xs font-black uppercase tracking-[0.18em] text-slate-400">{label}</p>
      <p className="mt-2 break-words text-sm font-black text-slate-900">{value}</p>
    </div>
  );
}

function AppRow({ app }: { app: PortalApp }): JSX.Element {
  return (
    <div className="flex items-center justify-between rounded-3xl border border-slate-200 bg-white/70 p-4">
      <div>
        <p className="font-black">{app.name}</p>
        <p className="text-sm font-medium text-slate-500">
          {app.cluster} · {app.owner}
        </p>
      </div>
      <Activity className="h-5 w-5 text-teal-600" />
    </div>
  );
}
