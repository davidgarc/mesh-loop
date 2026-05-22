from difflib import unified_diff
from typing import Protocol

from portal_api.schemas import AppCreate

MESH_TRUST_DOMAIN = "mesh.local"


class MeshPolicyApp(Protocol):
    name: str
    namespace: str
    cluster: str


def yaml_quote(value: str) -> str:
    escaped = (
        value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "\\r")
    )
    return f'"{escaped}"'


def app_git_path(app: AppCreate) -> str:
    return f"apps/{app.cluster}/{app.name}/app.yaml"


def mesh_policy_git_path(caller: MeshPolicyApp, callee: MeshPolicyApp) -> str:
    return f"mesh-policies/{callee.cluster}/{callee.name}/from-{caller.name}.yaml"


def waypoint_target_refs(callee: MeshPolicyApp) -> list[str]:
    names = [callee.name]
    if callee.name == "pricing":
        names.extend(["pricing-east", "pricing-west"])
    return names


def render_app_manifest(app: AppCreate) -> str:
    owner = yaml_quote(app.owner)
    image = yaml_quote(app.image)
    cluster = yaml_quote(app.cluster)
    app_name = yaml_quote(app.name)

    return f"""apiVersion: v1
kind: Namespace
metadata:
  name: {app.namespace}
  labels:
    istio.io/dataplane-mode: ambient
    app.kubernetes.io/part-of: mesh-loop
  annotations:
    mesh-loop.dev/owner: {owner}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {app.name}
  namespace: {app.namespace}
  labels:
    app.kubernetes.io/name: {app.name}
    app.kubernetes.io/part-of: mesh-loop
spec:
  replicas: {app.replicas}
  selector:
    matchLabels:
      app.kubernetes.io/name: {app.name}
  template:
    metadata:
      labels:
        app.kubernetes.io/name: {app.name}
        app.kubernetes.io/part-of: mesh-loop
    spec:
      nodeSelector:
        kubernetes.io/hostname: {app.cluster}-worker
      containers:
        - name: {app.name}
          image: {image}
          imagePullPolicy: IfNotPresent
          env:
            - name: APP_NAME
              value: {app_name}
            - name: CLUSTER_NAME
              value: {cluster}
          ports:
            - name: http
              containerPort: {app.port}
---
apiVersion: v1
kind: Service
metadata:
  name: {app.name}
  namespace: {app.namespace}
  labels:
    app.kubernetes.io/name: {app.name}
    app.kubernetes.io/part-of: mesh-loop
spec:
  selector:
    app.kubernetes.io/name: {app.name}
  ports:
    - name: http
      port: {app.port}
      targetPort: http
"""


def render_authorization_policy(
    *,
    request_id: int,
    caller: MeshPolicyApp,
    callee: MeshPolicyApp,
    port: int,
    path: str,
    required_scopes: str = "",
    audiences: str = "",
    methods: str = "",
    token_mode: str = "none",
    decision_comment: str,
) -> str:
    policy_name = f"from-{caller.name}"
    caller_ref = yaml_quote(f"{caller.cluster}/{caller.namespace}/{caller.name}")
    callee_ref = yaml_quote(f"{callee.cluster}/{callee.namespace}/{callee.name}")
    requested_path = yaml_quote(path)
    comment = yaml_quote(decision_comment)
    principal = yaml_quote(f"{MESH_TRUST_DOMAIN}/ns/{caller.namespace}/sa/default")
    principal_lines = f"              - {principal}"
    ztunnel_principals = [principal]
    if callee.name == "pricing":
        ztunnel_principals.append(
            yaml_quote(f"{MESH_TRUST_DOMAIN}/ns/istio-system/sa/istio-eastwestgateway")
        )
    ztunnel_principal_lines = "\n".join(f"              - {item}" for item in ztunnel_principals)
    token_conditions = render_token_conditions(
        required_scopes=required_scopes,
        audiences=audiences,
        token_mode=token_mode,
    )
    operation_block = render_operation_block(
        methods=methods,
        path=path,
        port=port,
        include_port=callee.name != "pricing",
    )
    forwarding_rule = ""
    if callee.name == "pricing" and token_mode == "none":
        waypoint_principal = yaml_quote(
            f"{MESH_TRUST_DOMAIN}/ns/{callee.namespace}/sa/pricing-waypoint"
        )
        eastwest_gateway_principal = yaml_quote(
            f"{MESH_TRUST_DOMAIN}/ns/istio-system/sa/istio-eastwestgateway"
        )
        forwarding_port = yaml_quote(str(port))
        forwarding_rule = f"""
    - from:
        - source:
            principals:
              - {principal}
              - {waypoint_principal}
              - {eastwest_gateway_principal}
      to:
        - operation:
            ports:
              - {forwarding_port}"""
    target_ref_lines = "\n".join(
        f'''    - group: ""
      kind: Service
      name: {name}'''
        for name in waypoint_target_refs(callee)
    )
    crosscluster_policy = ""
    if callee.name == "pricing" and caller.cluster != callee.cluster and token_mode == "none":
        local_cluster_service = f"{callee.name}-{callee.cluster}"
        crosscluster_target_refs = "\n".join(
            f'''    - group: ""
      kind: Service
      name: {name}'''
            for name in [callee.name, local_cluster_service]
        )
        crosscluster_policy = f"""---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: {policy_name}-crosscluster
  namespace: {callee.namespace}
  labels:
    app.kubernetes.io/part-of: mesh-loop
    mesh-loop.dev/generated-by: portal-api
    mesh-loop.dev/access-request-id: "{request_id}"
  annotations:
    mesh-loop.dev/caller: {caller_ref}
    mesh-loop.dev/callee: {callee_ref}
    mesh-loop.dev/requested-path: {requested_path}
    mesh-loop.dev/decision-comment: {comment}
    mesh-loop.dev/enforcement-layer: eastwest-forwarding
spec:
  targetRefs:
{crosscluster_target_refs}
  action: ALLOW
  rules:
    - {{}}
"""

    return f"""apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: {policy_name}
  namespace: {callee.namespace}
  labels:
    app.kubernetes.io/part-of: mesh-loop
    mesh-loop.dev/generated-by: portal-api
    mesh-loop.dev/access-request-id: "{request_id}"
  annotations:
    mesh-loop.dev/caller: {caller_ref}
    mesh-loop.dev/callee: {callee_ref}
    mesh-loop.dev/requested-path: {requested_path}
    mesh-loop.dev/decision-comment: {comment}
spec:
  targetRefs:
{target_ref_lines}
  action: ALLOW
  rules:
    - from:
        - source:
            principals:
{principal_lines}
{operation_block}
{token_conditions}
{forwarding_rule}
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: {policy_name}-ztunnel
  namespace: {callee.namespace}
  labels:
    app.kubernetes.io/part-of: mesh-loop
    mesh-loop.dev/generated-by: portal-api
    mesh-loop.dev/access-request-id: "{request_id}"
  annotations:
    mesh-loop.dev/caller: {caller_ref}
    mesh-loop.dev/callee: {callee_ref}
    mesh-loop.dev/requested-path: {requested_path}
    mesh-loop.dev/decision-comment: {comment}
    mesh-loop.dev/enforcement-layer: ztunnel
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: {callee.name}
  action: ALLOW
  rules:
    - from:
        - source:
            principals:
{ztunnel_principal_lines}
      to:
        - operation:
            ports:
              - "{port}"
{crosscluster_policy}"""


def split_csv_words(value: str) -> list[str]:
    normalized = value.replace(",", " ")
    return [item for item in (part.strip() for part in normalized.split()) if item]


def render_token_conditions(*, required_scopes: str, audiences: str, token_mode: str) -> str:
    conditions: list[tuple[str, list[str]]] = []
    if token_mode != "none":
        conditions.append(("request.auth.principal", ["*"]))
    scope_values = split_csv_words(required_scopes)
    if scope_values:
        conditions.append(("request.auth.claims[scp]", scope_values))
    audience_values = split_csv_words(audiences)
    if audience_values:
        conditions.append(("request.auth.audiences", audience_values))
    if not conditions:
        return ""

    lines = ["      when:"]
    for key, values in conditions:
        lines.extend(
            [
                f"        - key: {key}",
                "          values:",
            ]
        )
        lines.extend(f"            - {yaml_quote(value)}" for value in values)
    return "\n" + "\n".join(lines)


def render_operation_block(*, methods: str, path: str, port: int, include_port: bool) -> str:
    method_values = split_csv_words(methods)
    if not method_values and path == "/" and not include_port:
        return ""

    lines = [
        "      to:",
        "        - operation:",
    ]
    if method_values:
        lines.append("            methods:")
        lines.extend(f"              - {yaml_quote(method.upper())}" for method in method_values)
    if path != "/":
        lines.extend(
            [
                "            paths:",
                f"              - {yaml_quote(path)}",
            ]
        )
    if include_port:
        lines.append("            ports:")
        lines.append(f"              - {yaml_quote(str(port))}")
    return "\n" + "\n".join(lines)


def render_diff(path: str, old: str | None, new: str) -> str:
    old_lines = [] if old is None else old.splitlines(keepends=True)
    new_lines = new.splitlines(keepends=True)
    return "".join(
        unified_diff(
            old_lines,
            new_lines,
            fromfile=f"a/{path}",
            tofile=f"b/{path}",
        )
    )
