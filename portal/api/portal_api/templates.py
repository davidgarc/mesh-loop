from difflib import unified_diff

from portal_api.schemas import AppCreate


def yaml_quote(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def app_git_path(app: AppCreate) -> str:
    return f"apps/{app.cluster}/{app.name}/app.yaml"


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
