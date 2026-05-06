import pytest
from pydantic import ValidationError

from portal_api.schemas import AppCreate
from portal_api.templates import (
    app_git_path,
    mesh_policy_git_path,
    render_app_manifest,
    render_authorization_policy,
)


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


def test_authorization_policy_allows_caller_identity_on_port() -> None:
    caller = AppCreate(
        name="checkout",
        owner="team-commerce",
        namespace="checkout",
        cluster="east",
        image="mesh-loop/checkout:0.1.0",
        port=8080,
        replicas=1,
    )
    callee = AppCreate(
        name="pricing",
        owner="team-pricing",
        namespace="pricing",
        cluster="east",
        image="mesh-loop/pricing:0.1.0",
        port=8080,
        replicas=1,
    )

    manifest = render_authorization_policy(
        request_id=42,
        caller=caller,
        callee=callee,
        port=8080,
        path="/price",
        decision_comment="approved for demo",
    )

    assert mesh_policy_git_path(caller, callee) == "mesh-policies/east/pricing/from-checkout.yaml"
    assert "kind: AuthorizationPolicy" in manifest
    assert "name: from-checkout" in manifest
    assert "name: from-checkout-ztunnel" in manifest
    assert "namespace: pricing" in manifest
    assert "targetRefs:" in manifest
    assert "selector:" in manifest
    assert "kind: Service" in manifest
    assert "name: pricing" in manifest
    assert "name: pricing-east" in manifest
    assert "name: pricing-west" in manifest
    assert 'mesh-loop.dev/requested-path: "/price"' in manifest
    assert '"mesh.local/ns/checkout/sa/default"' in manifest
    assert '"mesh.local/ns/pricing/sa/pricing-waypoint"' in manifest
    assert '"mesh.local/ns/istio-system/sa/istio-eastwestgateway"' in manifest
    target_ref_policy, ztunnel_policy = manifest.split("---", 1)
    assert '- "8080"' not in target_ref_policy
    assert '- "8080"' in ztunnel_policy
