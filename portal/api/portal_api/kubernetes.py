import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import httpx


class KubernetesClientError(RuntimeError):
    pass


@dataclass(frozen=True)
class ArgoApplicationStatus:
    sync_status: str
    health_status: str
    running: bool
    message: str


class InClusterKubernetesClient:
    def __init__(self) -> None:
        host = os.getenv("KUBERNETES_SERVICE_HOST")
        port = os.getenv("KUBERNETES_SERVICE_PORT", "443")
        if not host:
            raise KubernetesClientError("not running inside Kubernetes")

        service_account_path = Path("/var/run/secrets/kubernetes.io/serviceaccount")
        self._base_url = f"https://{host}:{port}"
        self._token = (service_account_path / "token").read_text(encoding="utf-8")
        self._ca_path = service_account_path / "ca.crt"

    def get_argocd_application_status(self, name: str) -> ArgoApplicationStatus:
        response = httpx.get(
            f"{self._base_url}/apis/argoproj.io/v1alpha1/namespaces/argocd/applications/{name}",
            headers={"Authorization": f"Bearer {self._token}"},
            verify=str(self._ca_path),
            timeout=10.0,
        )
        if response.status_code == 404:
            return ArgoApplicationStatus(
                sync_status="Pending",
                health_status="Missing",
                running=False,
                message="Argo CD application has not been generated yet",
            )
        if response.status_code == 403:
            raise KubernetesClientError("portal API is not authorized to read Argo CD applications")
        if not response.is_success:
            raise KubernetesClientError(
                f"Kubernetes API request failed: status={response.status_code} body={response.text}"
            )

        payload = response.json()
        status = payload.get("status", {})
        sync_status = status.get("sync", {}).get("status", "Unknown")
        health_status = status.get("health", {}).get("status", "Unknown")
        running = sync_status == "Synced" and health_status == "Healthy"
        message = (
            "Application is synced and healthy"
            if running
            else self._status_message(status, sync_status, health_status)
        )
        return ArgoApplicationStatus(
            sync_status=sync_status,
            health_status=health_status,
            running=running,
            message=message,
        )

    def request_applicationset_refresh(self, name: str = "mesh-loop-apps") -> None:
        response = httpx.patch(
            f"{self._base_url}/apis/argoproj.io/v1alpha1/namespaces/argocd/applicationsets/{name}",
            headers={
                "Authorization": f"Bearer {self._token}",
                "Content-Type": "application/merge-patch+json",
            },
            json={
                "metadata": {
                    "annotations": {
                        "argocd.argoproj.io/application-set-refresh": "true",
                    }
                }
            },
            verify=str(self._ca_path),
            timeout=10.0,
        )
        if response.status_code == 404:
            raise KubernetesClientError(f"ApplicationSet {name} was not found")
        if response.status_code == 403:
            raise KubernetesClientError("portal API is not authorized to refresh ApplicationSets")
        if not response.is_success:
            raise KubernetesClientError(
                f"Kubernetes API request failed: status={response.status_code} body={response.text}"
            )

    @staticmethod
    def _status_message(status: dict[str, Any], sync_status: str, health_status: str) -> str:
        condition_messages = []
        for condition in status.get("conditions", [])[:2]:
            condition_type = condition.get("type", "Condition")
            message = condition.get("message")
            if message:
                condition_messages.append(f"{condition_type}: {message}")

        if condition_messages:
            return " | ".join(condition_messages)

        resource_messages = []
        for resource in status.get("resources", []):
            health = resource.get("health", {})
            resource_health = health.get("status")
            resource_status = resource.get("status")
            if resource_health in {None, "Healthy"} and resource_status in {None, "Synced"}:
                continue

            namespace = resource.get("namespace")
            name = resource.get("name", "unknown")
            kind = resource.get("kind", "Resource")
            identity = f"{kind}/{name}" if namespace is None else f"{kind}/{namespace}/{name}"
            detail = health.get("message") or resource_health or resource_status or "not ready"
            resource_messages.append(f"{identity}: {detail}")
            if len(resource_messages) == 3:
                break

        if resource_messages:
            return " | ".join(resource_messages)

        return f"Waiting for Argo CD sync; sync={sync_status} health={health_status}"

    def request_application_refresh(self, name: str) -> None:
        response = httpx.patch(
            f"{self._base_url}/apis/argoproj.io/v1alpha1/namespaces/argocd/applications/{name}",
            headers={
                "Authorization": f"Bearer {self._token}",
                "Content-Type": "application/merge-patch+json",
            },
            json={
                "metadata": {
                    "annotations": {
                        "argocd.argoproj.io/refresh": "hard",
                    }
                }
            },
            verify=str(self._ca_path),
            timeout=10.0,
        )
        if response.status_code == 404:
            raise KubernetesClientError(f"Application {name} was not found")
        if response.status_code == 403:
            raise KubernetesClientError("portal API is not authorized to refresh Applications")
        if not response.is_success:
            raise KubernetesClientError(
                f"Kubernetes API request failed: status={response.status_code} body={response.text}"
            )
