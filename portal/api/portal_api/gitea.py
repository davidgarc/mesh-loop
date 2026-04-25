import base64
from dataclasses import dataclass

import httpx

from portal_api.config import Settings


@dataclass(frozen=True)
class GiteaFile:
    path: str
    sha: str
    text: str


@dataclass(frozen=True)
class GiteaCommit:
    path: str
    branch: str
    commit_sha: str


class GiteaClientError(RuntimeError):
    pass


class GiteaClient:
    def __init__(self, settings: Settings) -> None:
        if settings.gitea_token is None:
            raise GiteaClientError("GITEA_TOKEN is not configured")

        self._base_url = settings.gitea_base_url.rstrip("/")
        self._owner = settings.gitea_owner
        self._repo = settings.gitea_repo
        self._branch = settings.gitea_branch
        self._headers = {
            "Authorization": f"token {settings.gitea_token.get_secret_value()}",
            "Content-Type": "application/json",
        }

    def get_file(self, path: str) -> GiteaFile | None:
        response = httpx.get(
            self._url(f"/contents/{path}"),
            headers=self._headers,
            params={"ref": self._branch},
            timeout=10.0,
        )
        if response.status_code == 404:
            return None
        self._raise_for_status(response)

        payload = response.json()
        content = payload.get("content", "")
        text = base64.b64decode(content).decode("utf-8")
        return GiteaFile(path=payload["path"], sha=payload["sha"], text=text)

    def upsert_file(self, path: str, text: str, message: str) -> GiteaCommit:
        existing = self.get_file(path)
        if existing is not None and existing.text == text:
            return GiteaCommit(path=path, branch=self._branch, commit_sha=existing.sha)

        data: dict[str, str] = {
            "branch": self._branch,
            "content": base64.b64encode(text.encode("utf-8")).decode("ascii"),
            "message": message,
        }
        if existing is not None:
            data["sha"] = existing.sha

        response = httpx.put(
            self._url(f"/contents/{path}"),
            headers=self._headers,
            json=data,
            timeout=15.0,
        )
        self._raise_for_status(response)
        payload = response.json()
        commit_sha = payload.get("commit", {}).get("sha") or payload.get("commit", {}).get("id")
        if not commit_sha:
            raise GiteaClientError("Gitea did not return a commit SHA")
        return GiteaCommit(path=path, branch=self._branch, commit_sha=commit_sha)

    def delete_file(self, path: str, message: str) -> GiteaCommit:
        existing = self.get_file(path)
        if existing is None:
            return GiteaCommit(path=path, branch=self._branch, commit_sha="")

        response = httpx.request(
            "DELETE",
            self._url(f"/contents/{path}"),
            headers=self._headers,
            json={
                "branch": self._branch,
                "message": message,
                "sha": existing.sha,
            },
            timeout=15.0,
        )
        self._raise_for_status(response)
        payload = response.json()
        commit_sha = payload.get("commit", {}).get("sha") or payload.get("commit", {}).get("id")
        if not commit_sha:
            raise GiteaClientError("Gitea did not return a commit SHA")
        return GiteaCommit(path=path, branch=self._branch, commit_sha=commit_sha)

    def _url(self, suffix: str) -> str:
        return f"{self._base_url}/api/v1/repos/{self._owner}/{self._repo}{suffix}"

    @staticmethod
    def _raise_for_status(response: httpx.Response) -> None:
        if response.is_success:
            return
        raise GiteaClientError(
            f"Gitea request failed: status={response.status_code} body={response.text}"
        )
