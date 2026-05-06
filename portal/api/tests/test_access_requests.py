from collections.abc import Iterator
from unittest.mock import MagicMock, patch

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

import portal_api.routers.access_requests as access_requests_module
from portal_api.db import Base, get_session
from portal_api.gitea import GiteaCommit
from portal_api.models import AccessRequestModel, AppModel  # noqa: F401  -- register tables


@pytest.fixture
def db_session() -> Iterator[Session]:
    engine = create_engine(
        "sqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    Base.metadata.create_all(engine)
    session_factory = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    session = session_factory()
    try:
        yield session
    finally:
        session.close()
        engine.dispose()


@pytest.fixture
def gitea_client() -> Iterator[MagicMock]:
    instance = MagicMock()
    instance.upsert_file.return_value = GiteaCommit(path="x", branch="main", commit_sha="sha")
    instance.delete_file.return_value = GiteaCommit(path="x", branch="main", commit_sha="sha")
    with patch.object(access_requests_module, "GiteaClient", return_value=instance):
        yield instance


@pytest.fixture
def client(db_session: Session, gitea_client: MagicMock) -> Iterator[TestClient]:
    with patch("portal_api.main.init_db"):
        from portal_api.main import app

    def override_session() -> Iterator[Session]:
        yield db_session

    app.dependency_overrides[get_session] = override_session
    try:
        with TestClient(app) as tc:
            yield tc
    finally:
        app.dependency_overrides.clear()


def _seed_app(session: Session, **fields: object) -> AppModel:
    cluster = fields["cluster"]
    name = fields["name"]
    record = AppModel(
        name=name,
        owner=fields.get("owner", "team-test"),
        namespace=fields.get("namespace", name),
        cluster=cluster,
        image=fields.get("image", "mesh-loop/test:0.1.0"),
        port=fields.get("port", 8080),
        replicas=fields.get("replicas", 1),
        git_path=f"apps/{cluster}/{name}/app.yaml",
        commit_sha="seed",
    )
    session.add(record)
    session.commit()
    session.refresh(record)
    return record


def _open_request(client: TestClient, caller_id: int, callee_id: int) -> int:
    response = client.post(
        "/access-requests",
        json={
            "caller_app_id": caller_id,
            "callee_app_id": callee_id,
            "port": 8080,
            "path": "/whoami",
            "justification": "demo",
        },
    )
    assert response.status_code == 201, response.text
    return response.json()["id"]


def test_approve_mirrors_policy_to_every_callee_cluster(
    client: TestClient,
    gitea_client: MagicMock,
    db_session: Session,
) -> None:
    caller = _seed_app(db_session, name="checkout", namespace="checkout", cluster="east")
    callee_east = _seed_app(db_session, name="pricing", namespace="pricing", cluster="east")
    _seed_app(db_session, name="pricing", namespace="pricing", cluster="west")

    request_id = _open_request(client, caller.id, callee_east.id)

    response = client.post(f"/access-requests/{request_id}/approve", json={"comment": "ok"})
    assert response.status_code == 200, response.text

    paths = sorted(call.kwargs["path"] for call in gitea_client.upsert_file.call_args_list)
    assert paths == [
        "mesh-policies/east/pricing/from-checkout.yaml",
        "mesh-policies/west/pricing/from-checkout.yaml",
    ]

    messages = [call.kwargs["message"] for call in gitea_client.upsert_file.call_args_list]
    assert any("on east" in m for m in messages)
    assert any("on west" in m for m in messages)


def test_approve_for_single_cluster_callee_writes_one_file(
    client: TestClient,
    gitea_client: MagicMock,
    db_session: Session,
) -> None:
    caller = _seed_app(db_session, name="checkout", namespace="checkout", cluster="east")
    callee = _seed_app(db_session, name="inventory", namespace="inventory", cluster="east")

    request_id = _open_request(client, caller.id, callee.id)

    response = client.post(f"/access-requests/{request_id}/approve", json={"comment": "ok"})
    assert response.status_code == 200, response.text

    assert gitea_client.upsert_file.call_count == 1
    assert (
        gitea_client.upsert_file.call_args.kwargs["path"]
        == "mesh-policies/east/inventory/from-checkout.yaml"
    )


def test_revoke_mirrors_deletion_to_every_callee_cluster(
    client: TestClient,
    gitea_client: MagicMock,
    db_session: Session,
) -> None:
    caller = _seed_app(db_session, name="checkout", namespace="checkout", cluster="east")
    callee_east = _seed_app(db_session, name="pricing", namespace="pricing", cluster="east")
    _seed_app(db_session, name="pricing", namespace="pricing", cluster="west")

    request_id = _open_request(client, caller.id, callee_east.id)
    client.post(f"/access-requests/{request_id}/approve", json={"comment": "ok"})

    response = client.post(f"/access-requests/{request_id}/revoke", json={"comment": "stop"})
    assert response.status_code == 200, response.text

    paths = sorted(call.kwargs["path"] for call in gitea_client.delete_file.call_args_list)
    assert paths == [
        "mesh-policies/east/pricing/from-checkout.yaml",
        "mesh-policies/west/pricing/from-checkout.yaml",
    ]


def test_request_caller_cluster_does_not_affect_mirroring(
    client: TestClient,
    gitea_client: MagicMock,
    db_session: Session,
) -> None:
    """Caller cluster is irrelevant: pricing is mirrored to all clusters either way."""
    _seed_app(db_session, name="checkout", namespace="checkout", cluster="east")
    caller_west = _seed_app(db_session, name="checkout", namespace="checkout", cluster="west")
    _seed_app(db_session, name="pricing", namespace="pricing", cluster="east")
    callee_west = _seed_app(db_session, name="pricing", namespace="pricing", cluster="west")

    request_id = _open_request(client, caller_west.id, callee_west.id)
    response = client.post(f"/access-requests/{request_id}/approve", json={"comment": "ok"})
    assert response.status_code == 200, response.text

    paths = sorted(call.kwargs["path"] for call in gitea_client.upsert_file.call_args_list)
    assert paths == [
        "mesh-policies/east/pricing/from-checkout.yaml",
        "mesh-policies/west/pricing/from-checkout.yaml",
    ]
