"""Runtime-Git, Argo, and evidence adapters for the standalone federation API."""

import base64
import json
import os
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Protocol

import httpx
from pydantic import ValidationError

from portal_api.config import Settings
from portal_api.federation_schemas import (
    ApplicationReconciliation,
    EffectiveEvidencePayload,
)


class FederationAdapterError(RuntimeError):
    pass


@dataclass(frozen=True)
class RepositoryChange:
    path: str
    content: str | None


@dataclass(frozen=True)
class RepositoryFile:
    path: str
    content: str


@dataclass(frozen=True)
class RepositorySnapshot:
    revision: str
    observed_at: datetime
    files: Mapping[str, RepositoryFile | None]


@dataclass(frozen=True)
class RepositoryCommit:
    changed: bool
    revision: str
    paths: tuple[str, ...]


class FederationRepository(Protocol):
    def read(self, paths: Sequence[str]) -> RepositorySnapshot: ...

    def commit(
        self,
        changes: Sequence[RepositoryChange],
        *,
        message: str,
        expected_revision: str,
    ) -> RepositoryCommit: ...


class ReconciliationProvider(Protocol):
    def read(self, applications: Mapping[str, str]) -> list[ApplicationReconciliation]: ...


class EvidenceProvider(Protocol):
    def read(self) -> EffectiveEvidencePayload | None: ...


class GiteaFederationRepository:
    """Atomic multi-file commits against only the configured federation repository."""

    def __init__(self, settings: Settings) -> None:
        if settings.gitea_token is None:
            raise FederationAdapterError("GITEA_TOKEN is not configured")
        self._base = settings.gitea_base_url.rstrip("/")
        self._owner = settings.gitea_owner
        self._repo = settings.federation_gitea_repo
        self._branch = settings.federation_gitea_branch
        self._headers = {
            "Authorization": f"token {settings.gitea_token.get_secret_value()}",
            "Content-Type": "application/json",
        }

    def read(self, paths: Sequence[str]) -> RepositorySnapshot:
        revision = self._head_revision()
        files: dict[str, RepositoryFile | None] = {}
        for path in paths:
            response = httpx.get(
                self._url(f"/contents/{path}"),
                headers=self._headers,
                params={"ref": revision},
                timeout=10.0,
            )
            if response.status_code == 404:
                files[path] = None
                continue
            self._raise(response)
            payload = response.json()
            content = base64.b64decode(payload["content"]).decode("utf-8")
            files[path] = RepositoryFile(path=path, content=content)
        return RepositorySnapshot(revision=revision, observed_at=datetime.now(UTC), files=files)

    def commit(
        self,
        changes: Sequence[RepositoryChange],
        *,
        message: str,
        expected_revision: str,
    ) -> RepositoryCommit:
        head = self._head_revision()
        if head != expected_revision:
            raise FederationAdapterError(
                f"runtime Git advanced: expected {expected_revision}, found {head}"
            )
        current = self.read([change.path for change in changes])
        if current.revision != head:
            raise FederationAdapterError(
                f"runtime Git advanced: expected {head}, found {current.revision}"
            )
        changed = tuple(
            change
            for change in changes
            if (current.files[change.path].content if current.files[change.path] else None)
            != change.content
        )
        if not changed:
            return RepositoryCommit(False, head, tuple(change.path for change in changes))

        commit_response = httpx.get(
            self._url(f"/git/commits/{head}"), headers=self._headers, timeout=10.0
        )
        self._raise(commit_response)
        commit_payload = commit_response.json()
        base_tree = commit_payload.get("commit", {}).get("tree", {}).get("sha")
        if not base_tree:
            raise FederationAdapterError("Gitea commit response lacks a base tree SHA")
        entries = []
        for change in changed:
            entry: dict[str, str | None] = {
                "path": change.path,
                "mode": "100644",
                "type": "blob",
            }
            if change.content is None:
                entry["sha"] = None
            else:
                entry["content"] = change.content
            entries.append(entry)
        tree_response = httpx.post(
            self._url("/git/trees"),
            headers=self._headers,
            json={"base_tree": base_tree, "tree": entries},
            timeout=15.0,
        )
        self._raise(tree_response)
        tree_sha = tree_response.json()["sha"]
        create_response = httpx.post(
            self._url("/git/commits"),
            headers=self._headers,
            json={"message": message, "tree": tree_sha, "parents": [head]},
            timeout=15.0,
        )
        self._raise(create_response)
        revision = create_response.json()["sha"]
        ref_response = httpx.patch(
            self._url(f"/git/refs/heads/{self._branch}"),
            headers=self._headers,
            json={"sha": revision, "force": False},
            timeout=15.0,
        )
        self._raise(ref_response)
        return RepositoryCommit(True, revision, tuple(change.path for change in changes))

    def _head_revision(self) -> str:
        response = httpx.get(
            self._url(f"/branches/{self._branch}"), headers=self._headers, timeout=10.0
        )
        self._raise(response)
        revision = response.json().get("commit", {}).get("id")
        if not revision:
            raise FederationAdapterError("Gitea branch response lacks a commit revision")
        return str(revision)

    def _url(self, suffix: str) -> str:
        return f"{self._base}/api/v1/repos/{self._owner}/{self._repo}{suffix}"

    @staticmethod
    def _raise(response: httpx.Response) -> None:
        if response.is_success:
            return
        raise FederationAdapterError(
            f"Gitea request failed: status={response.status_code} body={response.text}"
        )


class ManagementKubernetesFederationProvider:
    """Reads only management-cluster Applications and one sanitized evidence ConfigMap."""

    def __init__(self, settings: Settings) -> None:
        host = os.getenv("KUBERNETES_SERVICE_HOST")
        port = os.getenv("KUBERNETES_SERVICE_PORT", "443")
        if not host:
            raise FederationAdapterError("not running inside the management Kubernetes cluster")
        service_account = Path("/var/run/secrets/kubernetes.io/serviceaccount")
        self._base = f"https://{host}:{port}"
        self._headers = {
            "Authorization": f"Bearer {(service_account / 'token').read_text(encoding='utf-8')}"
        }
        self._verify = str(service_account / "ca.crt")
        self._evidence_namespace = settings.federation_evidence_namespace
        self._evidence_configmap = settings.federation_evidence_configmap
        self._evidence_key = settings.federation_evidence_key

    def read(self, applications: Mapping[str, str]) -> list[ApplicationReconciliation]:
        results = []
        for cluster, name in applications.items():
            response = self._get(
                f"/apis/argoproj.io/v1alpha1/namespaces/argocd/applications/{name}"
            )
            status = response.get("status", {})
            results.append(
                ApplicationReconciliation(
                    name=name,
                    cluster=cluster,
                    revision=status.get("sync", {}).get("revision"),
                    sync_status=status.get("sync", {}).get("status", "Unknown"),
                    health_status=status.get("health", {}).get("status", "Unknown"),
                    matches_desired_revision=False,
                )
            )
        return results

    def read_evidence(self) -> EffectiveEvidencePayload | None:
        try:
            payload = self._get(
                "/api/v1/namespaces/"
                f"{self._evidence_namespace}/configmaps/{self._evidence_configmap}"
            )
        except FederationAdapterError as exc:
            if "status=404" in str(exc):
                return None
            raise
        encoded = payload.get("data", {}).get(self._evidence_key)
        if not encoded:
            raise FederationAdapterError("federation evidence ConfigMap lacks its configured key")
        try:
            return EffectiveEvidencePayload.model_validate(json.loads(encoded))
        except (json.JSONDecodeError, ValidationError) as exc:
            raise FederationAdapterError("federation evidence ConfigMap is invalid") from exc

    def _get(self, path: str) -> dict:
        response = httpx.get(
            f"{self._base}{path}",
            headers=self._headers,
            verify=self._verify,
            timeout=10.0,
        )
        if not response.is_success:
            raise FederationAdapterError(
                f"management Kubernetes request failed: status={response.status_code}"
            )
        return response.json()


class ManagementEvidenceProvider:
    def __init__(self, provider: ManagementKubernetesFederationProvider) -> None:
        self._provider = provider

    def read(self) -> EffectiveEvidencePayload | None:
        return self._provider.read_evidence()
