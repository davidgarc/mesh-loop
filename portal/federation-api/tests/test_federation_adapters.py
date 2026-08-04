"""Focused tests for the live Gitea repository transaction boundary."""

import base64
from typing import Any

import pytest
from pydantic import SecretStr

from portal_api import federation_adapters
from portal_api.config import Settings
from portal_api.federation_adapters import (
    FederationAdapterError,
    GiteaFederationRepository,
    RepositoryChange,
)

REV_A = "a" * 40
REV_B = "b" * 40


class FakeResponse:
    def __init__(self, status_code: int, payload: dict[str, Any] | None = None) -> None:
        self.status_code = status_code
        self._payload = payload or {}
        self.text = "" if status_code < 400 else "request failed"

    @property
    def is_success(self) -> bool:
        return 200 <= self.status_code < 300

    def json(self) -> dict[str, Any]:
        return self._payload


def _repository() -> GiteaFederationRepository:
    return GiteaFederationRepository(
        Settings(
            gitea_base_url="http://gitea.test",
            gitea_owner="mesh",
            gitea_token=SecretStr("token"),
            federation_gitea_repo="federation",
            federation_gitea_branch="main",
        )
    )


def _encoded(content: str) -> str:
    return base64.b64encode(content.encode()).decode()


def test_commit_uses_one_atomic_change_files_request(monkeypatch: pytest.MonkeyPatch) -> None:
    contents = {
        "update.yaml": {"content": _encoded("old"), "sha": "blob-update"},
        "delete.yaml": {"content": _encoded("remove"), "sha": "blob-delete"},
    }
    posts: list[tuple[str, dict[str, Any]]] = []

    def fake_get(url: str, **_: Any) -> FakeResponse:
        if url.endswith("/branches/main"):
            return FakeResponse(200, {"commit": {"id": REV_A}})
        path = url.split("/contents/", 1)[1]
        return FakeResponse(200, contents[path]) if path in contents else FakeResponse(404)

    def fake_post(url: str, *, json: dict[str, Any], **_: Any) -> FakeResponse:
        posts.append((url, json))
        return FakeResponse(201, {"commit": {"sha": REV_B}})

    monkeypatch.setattr(federation_adapters.httpx, "get", fake_get)
    monkeypatch.setattr(federation_adapters.httpx, "post", fake_post)

    result = _repository().commit(
        [
            RepositoryChange("update.yaml", "new"),
            RepositoryChange("create.yaml", "created"),
            RepositoryChange("delete.yaml", None),
        ],
        message="bounded change",
        expected_revision=REV_A,
    )

    assert result.changed is True
    assert result.revision == REV_B
    assert len(posts) == 1
    assert posts[0][0].endswith("/contents")
    assert posts[0][1] == {
        "branch": "main",
        "message": "bounded change",
        "files": [
            {
                "operation": "update",
                "path": "update.yaml",
                "sha": "blob-update",
                "content": _encoded("new"),
            },
            {
                "operation": "create",
                "path": "create.yaml",
                "content": _encoded("created"),
            },
            {"operation": "delete", "path": "delete.yaml", "sha": "blob-delete"},
        ],
    }


def test_commit_rejects_a_stale_expected_revision(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        federation_adapters.httpx,
        "get",
        lambda *_args, **_kwargs: FakeResponse(200, {"commit": {"id": REV_B}}),
    )

    with pytest.raises(FederationAdapterError, match="runtime Git advanced"):
        _repository().commit(
            [RepositoryChange("update.yaml", "new")],
            message="must not commit",
            expected_revision=REV_A,
        )


def test_commit_requires_blob_precondition_for_existing_file(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    def fake_get(url: str, **_: Any) -> FakeResponse:
        if url.endswith("/branches/main"):
            return FakeResponse(200, {"commit": {"id": REV_A}})
        return FakeResponse(200, {"content": _encoded("old")})

    monkeypatch.setattr(federation_adapters.httpx, "get", fake_get)

    with pytest.raises(FederationAdapterError, match="lacks a blob SHA"):
        _repository().commit(
            [RepositoryChange("update.yaml", "new")],
            message="must not commit",
            expected_revision=REV_A,
        )

