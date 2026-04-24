import pytest
from pydantic import ValidationError

from portal_api.schemas import AppCreate
from portal_api.templates import app_git_path, render_app_manifest


def test_app_manifest_is_ambient_and_deterministic() -> None:
    app = AppCreate(
        name="orders",
        owner="team-commerce",
        namespace="orders",
        cluster="east",
        image="mesh-loop/pricing:0.1.0",
        port=8080,
        replicas=2,
    )

    manifest = render_app_manifest(app)

    assert app_git_path(app) == "apps/east/orders/app.yaml"
    assert "istio.io/dataplane-mode: ambient" in manifest
    assert "kubernetes.io/hostname: east-worker" in manifest
    assert 'image: "mesh-loop/pricing:0.1.0"' in manifest
    assert "replicas: 2" in manifest


def test_image_tag_must_be_explicit_and_not_latest() -> None:
    with pytest.raises(ValidationError):
        AppCreate(
            name="orders",
            owner="team-commerce",
            namespace="orders",
            cluster="east",
            image="nginx",
            port=80,
            replicas=1,
        )

    with pytest.raises(ValidationError):
        AppCreate(
            name="orders",
            owner="team-commerce",
            namespace="orders",
            cluster="east",
            image="nginx:latest",
            port=80,
            replicas=1,
        )
