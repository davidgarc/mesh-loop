"""Focused state, transition, ownership, and failure tests."""

from collections.abc import Mapping, Sequence
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from portal_api.federation_adapters import (
    FederationAdapterError,
    RepositoryChange,
    RepositoryCommit,
    RepositoryFile,
    RepositorySnapshot,
)
from portal_api.federation_auth import FederationActor
from portal_api.federation_manifests import (
    EXACT_ALLOW_MANIFEST,
    FederationManifestCatalog,
    ManifestCatalogError,
)
from portal_api.federation_schemas import (
    ApplicationReconciliation,
    EffectiveDomainEvidence,
    EffectiveEvidencePayload,
    EffectiveGrantEvidence,
    EffectiveProbeEvidence,
    EffectiveTrustEvidence,
    FederationActionRequest,
)
from portal_api.federation_service import (
    FederationApprovalError,
    FederationConflict,
    FederationNotFound,
    FederationService,
)
from portal_api.federation_topology import GRANTS, TRUST_RELATIONSHIPS
from portal_api.routers.federation import get_federation_actor, get_federation_service

NOW = datetime(2026, 8, 3, 20, 0, tzinfo=UTC)
REV_A = "a" * 40
REV_B = "b" * 40
HISTORICAL_REVISIONS = ("1" * 40, "2" * 40, "3" * 40, "4" * 40)


class FakeRepository:
    def __init__(self, files: dict[str, str | None], revision: str = REV_A) -> None:
        self.files = files
        self.revision = revision
        self.commits: list[tuple[RepositoryChange, ...]] = []
        self.fail = False

    def read(self, paths: Sequence[str]) -> RepositorySnapshot:
        if self.fail:
            raise FederationAdapterError("runtime Git unavailable")
        return RepositorySnapshot(
            revision=self.revision,
            observed_at=NOW,
            files={
                path: None
                if self.files.get(path) is None
                else RepositoryFile(path=path, content=self.files[path] or "")
                for path in paths
            },
        )

    def commit(
        self,
        changes: Sequence[RepositoryChange],
        *,
        message: str,
        expected_revision: str,
    ) -> RepositoryCommit:
        if expected_revision != self.revision:
            raise FederationAdapterError(
                f"runtime Git advanced: expected {expected_revision}, found {self.revision}"
            )
        changed = any(self.files.get(item.path) != item.content for item in changes)
        if changed:
            for item in changes:
                self.files[item.path] = item.content
            self.revision = REV_B if self.revision == REV_A else "c" * 40
            self.commits.append(tuple(changes))
        return RepositoryCommit(changed, self.revision, tuple(item.path for item in changes))


class FakeReconciliation:
    def __init__(self, revision: str = REV_A, *, synced: bool = True) -> None:
        self.revision = revision
        self.synced = synced
        self.fail = False

    def read(self, applications: Mapping[str, str]) -> list[ApplicationReconciliation]:
        if self.fail:
            raise FederationAdapterError("Argo status unavailable")
        return [
            ApplicationReconciliation(
                name=name,
                cluster=cluster,
                revision=self.revision,
                sync_status="Synced" if self.synced else "OutOfSync",
                health_status="Healthy",
                matches_desired_revision=False,
            )
            for cluster, name in applications.items()
        ]


class FakeEvidence:
    def __init__(self, payload: EffectiveEvidencePayload | None) -> None:
        self.payload = payload
        self.fail = False

    def read(self) -> EffectiveEvidencePayload | None:
        if self.fail:
            raise FederationAdapterError("evidence ConfigMap unreadable")
        return self.payload


def _trust_manifest(subject: str, state: str) -> str:
    certificate = (
        "" if state == "unbound" else f"  caCertificates:\n    - trustDomains: [{subject}]\n"
    )
    return f"""apiVersion: v1
kind: ConfigMap
metadata:
  name: istio
  namespace: istio-system
  annotations:
    mesh-loop.dev/test-state: {state}
data:
  mesh: |
    trustDomain: local.mesh.local
{certificate}"""


@pytest.fixture
def catalog(tmp_path: Path) -> FederationManifestCatalog:
    for relationship in TRUST_RELATIONSHIPS:
        subject = "b02.mesh.local" if relationship.subject_domain_id == "b02" else "b01.mesh.local"
        for cluster in relationship.clusters:
            directory = tmp_path / relationship.id / cluster
            directory.mkdir(parents=True)
            for state in ("bound", "unbound"):
                (directory / f"{state}.yaml").write_text(
                    _trust_manifest(subject, state), encoding="utf-8"
                )
    return FederationManifestCatalog(tmp_path)


def _initial_files(catalog: FederationManifestCatalog) -> dict[str, str | None]:
    files: dict[str, str | None] = {}
    for relationship in TRUST_RELATIONSHIPS:
        for cluster, path in zip(relationship.clusters, relationship.runtime_paths, strict=True):
            files[path] = catalog.trust_manifest(relationship, cluster, bound=True)
    for grant in GRANTS:
        for path in grant.runtime_paths:
            files[path] = None
    return files


def _evidence(revision: str, observed_at: datetime = NOW) -> EffectiveEvidencePayload:
    historical = [candidate for candidate in HISTORICAL_REVISIONS if candidate != revision]
    stage_revisions = {
        "trustless": historical[0],
        "trust-only": historical[1],
        "exact-grant": historical[2],
        "sibling-denied": historical[2],
        "revoked": revision,
    }
    stage_expectations = {
        "trustless": (
            "FAILED",
            503,
            None,
            False,
            "CERTIFICATE_VERIFY_FAILED; B02 app unchanged",
        ),
        "trust-only": (
            "DENIED",
            403,
            GRANTS[0].principal,
            False,
            "B02 RBAC default-deny; app unchanged",
        ),
        "exact-grant": ("ALLOWED", 200, GRANTS[0].principal, True, None),
        "sibling-denied": (
            "DENIED",
            403,
            "spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling",
            False,
            "B02 RBAC denied sibling identity",
        ),
        "revoked": (
            "DENIED",
            403,
            GRANTS[0].principal,
            False,
            "principal absent from B02 listeners; B02 RBAC denied",
        ),
    }
    probes = []
    for stage, (
        result,
        http_status,
        principal,
        has_marker,
        failure_detail,
    ) in stage_expectations.items():
        for source in ("b01-a", "b01-b"):
            for destination in ("b02-a", "b02-b"):
                probes.append(
                    EffectiveProbeEvidence(
                        id=f"{stage}-{source}-{destination}",
                        desired_revision=stage_revisions[stage],
                        evidence_revision=(
                            f"p6-{stage}-{source}-{destination}-{stage_revisions[stage][:12]}"
                        ),
                        result=result,
                        http_status=http_status,
                        observed_principal=principal,
                        source_cluster=source,
                        destination_cluster=destination,
                        destination_marker=destination if has_marker else None,
                        failure_detail=failure_detail,
                    )
                )
    return EffectiveEvidencePayload(
        schema_version="mesh-loop.federation.evidence/v1",
        evidence_revision="evidence-1",
        desired_revision=revision,
        observed_at=observed_at,
        domains=[
            EffectiveDomainEvidence(domain_id="b01", root_fingerprints=["B01-FP"]),
            EffectiveDomainEvidence(domain_id="b02", root_fingerprints=["B02-FP"]),
        ],
        trust_relationships=[
            EffectiveTrustEvidence(
                id=item.id,
                bound=True,
                validator_root_fingerprints=[f"{item.validator_domain_id}-FP"],
            )
            for item in TRUST_RELATIONSHIPS
        ],
        grants=[EffectiveGrantEvidence(id=GRANTS[0].id, enforced=False, observed_principal=None)],
        probes=probes,
    )


def _service(
    catalog: FederationManifestCatalog,
    *,
    repository: FakeRepository | None = None,
    reconciliation: FakeReconciliation | None = None,
    evidence: FakeEvidence | None = None,
) -> tuple[FederationService, FakeRepository, FakeReconciliation, FakeEvidence]:
    repository = repository or FakeRepository(_initial_files(catalog))
    reconciliation = reconciliation or FakeReconciliation()
    evidence = evidence or FakeEvidence(_evidence(repository.revision))
    return (
        FederationService(
            repository,
            reconciliation,
            evidence,
            catalog,
            evidence_max_age_seconds=300,
            clock=lambda: NOW,
        ),
        repository,
        reconciliation,
        evidence,
    )


def _request(resource_id: str, revision: str = REV_A) -> FederationActionRequest:
    return FederationActionRequest(
        resource_id=resource_id,
        expected_revision=revision,
        reason="approved for the bounded test",
    )


def _actor(owner: str) -> FederationActor:
    return FederationActor(subject="authenticated-owner@example.test", owner=owner)


def test_state_separates_desired_reconciled_and_effective(
    catalog: FederationManifestCatalog,
) -> None:
    reconciliation = FakeReconciliation(synced=False)
    service, _, _, _ = _service(catalog, reconciliation=reconciliation)

    state = service.state()

    assert state.desired.revision == REV_A
    assert state.reconciliation.reconciled is False
    assert state.effective.current is True
    assert state.effective.reason == "CURRENT"
    assert state.workloads[0].spiffe_id == "spiffe://b01.mesh.local/ns/checkout/sa/checkout"
    assert {cluster for domain in state.domains for cluster in domain.clusters} == {
        "b01-a",
        "b01-b",
        "b02-a",
        "b02-b",
    }


def test_synced_argo_never_manufactures_effective_state(
    catalog: FederationManifestCatalog,
) -> None:
    service, _, _, _ = _service(catalog, evidence=FakeEvidence(_evidence("d" * 40)))

    state = service.state()

    assert state.reconciliation.reconciled is True
    assert state.effective.current is False
    assert state.effective.reason == "REVISION_MISMATCH"


def test_stale_evidence_is_visible_but_not_current(catalog: FederationManifestCatalog) -> None:
    old = NOW - timedelta(seconds=301)
    service, _, _, _ = _service(catalog, evidence=FakeEvidence(_evidence(REV_A, old)))

    state = service.state()

    assert state.effective.available is True
    assert state.effective.stale is True
    assert state.effective.current is False
    assert state.effective.reason == "STALE"


def test_grant_and_revoke_commit_only_exact_b02_policy(catalog: FederationManifestCatalog) -> None:
    service, repository, _, _ = _service(catalog)
    grant = GRANTS[0]

    granted = service.act("grant", _request(grant.id), _actor(grant.owner))

    assert granted.desired.revision == REV_B
    assert granted.desired.paths == list(grant.runtime_paths)
    assert all(item.content == EXACT_ALLOW_MANIFEST for item in repository.commits[-1])
    assert "- b01.mesh.local/ns/checkout/sa/checkout" in EXACT_ALLOW_MANIFEST
    assert "spiffe://b01.mesh.local" not in EXACT_ALLOW_MANIFEST
    assert granted.effective.current is False
    assert granted.effective.reason == "REVISION_MISMATCH"

    revoked = service.act("revoke", _request(grant.id, REV_B), _actor(grant.owner))

    assert all(item.content is None for item in repository.commits[-1])
    assert revoked.desired.paths == list(grant.runtime_paths)


def test_trust_transition_uses_only_configured_manifests(
    catalog: FederationManifestCatalog,
) -> None:
    service, repository, _, _ = _service(catalog)
    relationship = TRUST_RELATIONSHIPS[0]

    response = service.act(
        "trust-remove", _request(relationship.id), _actor(relationship.owner)
    )

    assert response.desired.paths == list(relationship.runtime_paths)
    for cluster, change in zip(relationship.clusters, repository.commits[-1], strict=True):
        assert change.content == catalog.trust_manifest(relationship, cluster, bound=False)
        assert "PRIVATE KEY" not in (change.content or "")

    rebound = service.act(
        "trust-bind", _request(relationship.id, REV_B), _actor(relationship.owner)
    )
    assert rebound.desired.changed is True
    for cluster, change in zip(relationship.clusters, repository.commits[-1], strict=True):
        assert change.content == catalog.trust_manifest(relationship, cluster, bound=True)


def test_trust_removal_requires_grant_revocation(catalog: FederationManifestCatalog) -> None:
    files = _initial_files(catalog)
    for path in GRANTS[0].runtime_paths:
        files[path] = EXACT_ALLOW_MANIFEST
    service, repository, _, _ = _service(catalog, repository=FakeRepository(files))

    with pytest.raises(FederationConflict, match="revoke every exact grant"):
        service.act(
            "trust-remove",
            _request(TRUST_RELATIONSHIPS[0].id),
            _actor(TRUST_RELATIONSHIPS[0].owner),
        )

    assert repository.commits == []


def test_grant_requires_both_configured_trust_relationships(
    catalog: FederationManifestCatalog,
) -> None:
    files = _initial_files(catalog)
    relationship = TRUST_RELATIONSHIPS[0]
    for cluster, path in zip(relationship.clusters, relationship.runtime_paths, strict=True):
        files[path] = catalog.trust_manifest(relationship, cluster, bound=False)
    service, repository, _, _ = _service(catalog, repository=FakeRepository(files))

    with pytest.raises(FederationConflict, match="both configured trust relationships"):
        service.act("grant", _request(GRANTS[0].id), _actor(GRANTS[0].owner))

    assert repository.commits == []


def test_destination_and_pki_ownership_are_not_interchangeable(
    catalog: FederationManifestCatalog,
) -> None:
    service, _, _, _ = _service(catalog)

    with pytest.raises(FederationApprovalError):
        service.act("grant", _request(GRANTS[0].id), _actor("PKI/Security"))
    with pytest.raises(FederationApprovalError):
        service.act(
            "trust-remove",
            _request(TRUST_RELATIONSHIPS[0].id),
            _actor("B02 Pricing Owner"),
        )


def test_optimistic_revision_conflict_prevents_commit(catalog: FederationManifestCatalog) -> None:
    service, repository, _, _ = _service(catalog)

    with pytest.raises(FederationConflict):
        service.act(
            "grant", _request(GRANTS[0].id, "f" * 40), _actor(GRANTS[0].owner)
        )

    assert repository.commits == []


def test_provider_failures_remain_explicit(catalog: FederationManifestCatalog) -> None:
    repository = FakeRepository(_initial_files(catalog))
    repository.fail = True
    evidence = FakeEvidence(None)
    evidence.fail = True
    reconciliation = FakeReconciliation()
    reconciliation.fail = True
    service, _, _, _ = _service(
        catalog,
        repository=repository,
        evidence=evidence,
        reconciliation=reconciliation,
    )

    state = service.state()

    assert state.desired.available is False
    assert state.reconciliation.available is False
    assert state.effective.available is False
    assert state.effective.reason == "INVALID"


def test_http_contract_uses_camel_case_and_guided_action(
    catalog: FederationManifestCatalog,
) -> None:
    service, _, _, _ = _service(catalog)
    from portal_api.main import app

    app.dependency_overrides[get_federation_service] = lambda: service
    app.dependency_overrides[get_federation_actor] = lambda: _actor(GRANTS[0].owner)
    try:
        with TestClient(app) as client:
            state = client.get("/federation/state")
            action = client.post(
                "/federation/actions/grant",
                json={
                    "resourceId": GRANTS[0].id,
                    "expectedRevision": REV_A,
                    "reason": "approved for the bounded HTTP test",
                },
            )
    finally:
        app.dependency_overrides.clear()

    assert state.status_code == 200
    assert state.json()["topologyRevision"] == "mesh-loop-federation-v1"
    assert "effective" in state.json()
    assert action.status_code == 200
    assert action.json()["desired"]["paths"] == list(GRANTS[0].runtime_paths)
    assert action.json()["approval"] == {
        "owner": GRANTS[0].owner,
        "approvedBy": "authenticated-owner@example.test",
        "reason": "approved for the bounded HTTP test",
    }


def test_standalone_app_exposes_only_health_and_federation_routes() -> None:
    from portal_api.main import app

    paths = sorted(
        route.path
        for route in app.routes
        if not route.path.startswith(("/docs", "/openapi", "/redoc"))
    )

    assert paths == [
        "/federation/actions/grant",
        "/federation/actions/revoke",
        "/federation/actions/trust-bind",
        "/federation/actions/trust-remove",
        "/federation/state",
        "/healthz",
    ]


def test_mutation_requires_authenticated_actor(catalog: FederationManifestCatalog) -> None:
    service, _, _, _ = _service(catalog)
    from portal_api.main import app

    app.dependency_overrides[get_federation_service] = lambda: service
    try:
        with TestClient(app) as client:
            response = client.post(
                "/federation/actions/grant",
                json={
                    "resourceId": GRANTS[0].id,
                    "expectedRevision": REV_A,
                    "reason": "caller has no authenticated owner",
                },
            )
    finally:
        app.dependency_overrides.clear()

    assert response.status_code == 401
    assert response.headers["www-authenticate"] == "Bearer"


def test_caller_asserted_approval_fields_are_rejected(
    catalog: FederationManifestCatalog,
) -> None:
    service, _, _, _ = _service(catalog)
    from portal_api.main import app

    app.dependency_overrides[get_federation_service] = lambda: service
    app.dependency_overrides[get_federation_actor] = lambda: _actor(GRANTS[0].owner)
    try:
        with TestClient(app) as client:
            response = client.post(
                "/federation/actions/grant",
                json={
                    "resourceId": GRANTS[0].id,
                    "expectedRevision": REV_A,
                    "reason": "server derives approver identity",
                    "approval": {
                        "owner": GRANTS[0].owner,
                        "approvedBy": "self-asserted@example.test",
                        "reason": "must not be accepted",
                    },
                },
            )
    finally:
        app.dependency_overrides.clear()

    assert response.status_code == 422


def test_absent_evidence_is_never_current(catalog: FederationManifestCatalog) -> None:
    service, _, _, _ = _service(catalog, evidence=FakeEvidence(None))

    state = service.state()

    assert state.effective.available is False
    assert state.effective.current is False
    assert state.effective.reason == "ABSENT"


def test_invalid_evidence_scope_is_never_current(catalog: FederationManifestCatalog) -> None:
    evidence = _evidence(REV_A).model_copy(
        update={"domains": [EffectiveDomainEvidence(domain_id="b01", root_fingerprints=[])]}
    )
    service, _, _, _ = _service(catalog, evidence=FakeEvidence(evidence))

    state = service.state()

    assert state.effective.available is False
    assert state.effective.current is False
    assert state.effective.reason == "INVALID"


def test_unknown_resource_id_cannot_create_a_grant(catalog: FederationManifestCatalog) -> None:
    service, repository, _, _ = _service(catalog)

    with pytest.raises(FederationNotFound):
        service.act(
            "grant",
            _request("b01-checkout-to-anything"),
            _actor(GRANTS[0].owner),
        )

    assert repository.commits == []


def test_idempotent_grant_does_not_create_a_revision(
    catalog: FederationManifestCatalog,
) -> None:
    files = _initial_files(catalog)
    for path in GRANTS[0].runtime_paths:
        files[path] = EXACT_ALLOW_MANIFEST
    service, repository, _, _ = _service(catalog, repository=FakeRepository(files))

    response = service.act("grant", _request(GRANTS[0].id), _actor(GRANTS[0].owner))

    assert response.desired.changed is False
    assert response.desired.revision == REV_A
    assert repository.commits == []


def test_trust_catalog_rejects_secret_bearing_configuration(tmp_path: Path) -> None:
    relationship = TRUST_RELATIONSHIPS[0]
    path = tmp_path / relationship.id / relationship.clusters[0]
    path.mkdir(parents=True)
    (path / "bound.yaml").write_text(
        "apiVersion: v1\nkind: Secret\nmetadata:\n  name: istio\n  namespace: istio-system\n",
        encoding="utf-8",
    )
    unsafe = FederationManifestCatalog(tmp_path)

    with pytest.raises(ManifestCatalogError, match="prohibited material"):
        unsafe.trust_manifest(relationship, relationship.clusters[0], bound=True)


def test_probe_contract_retains_revision_and_ambiguity_evidence(
    catalog: FederationManifestCatalog,
) -> None:
    service, _, _, _ = _service(catalog)

    probe = next(
        item for item in service.state().effective.probes if item.id == "revoked-b01-a-b02-a"
    )

    assert probe.desired_revision == REV_A
    assert probe.evidence_revision.endswith(REV_A[:12])
    assert probe.destination_marker is None
    assert probe.failure_detail == "principal absent from B02 listeners; B02 RBAC denied"


def test_exact_five_stage_probe_matrix_is_current(catalog: FederationManifestCatalog) -> None:
    service, _, _, _ = _service(catalog)

    effective = service.state().effective
    probes = {probe.id: probe for probe in effective.probes}

    assert effective.current is True
    assert len(probes) == 20
    assert {probe_id.rsplit("-b01-", maxsplit=1)[0] for probe_id in probes} == {
        "trustless",
        "trust-only",
        "exact-grant",
        "sibling-denied",
        "revoked",
    }
    assert {
        probe.desired_revision
        for probe_id, probe in probes.items()
        if probe_id.startswith("revoked-")
    } == {REV_A}


@pytest.mark.parametrize(
    ("stage_prefixes", "current_prefix"),
    [
        (("trustless-",), "trustless-"),
        (("trustless-", "trust-only-"), "trust-only-"),
        (
            ("trustless-", "trust-only-", "exact-grant-", "sibling-denied-"),
            "exact-grant-",
        ),
    ],
)
def test_exact_cumulative_stage_matrix_is_current(
    catalog: FederationManifestCatalog,
    stage_prefixes: tuple[str, ...],
    current_prefix: str,
) -> None:
    evidence = _evidence(REV_A)
    probes = [
        probe for probe in evidence.probes if probe.id.startswith(stage_prefixes)
    ]
    current_revision = next(
        probe.desired_revision for probe in probes if probe.id.startswith(current_prefix)
    )
    service, _, _, _ = _service(
        catalog,
        repository=FakeRepository(_initial_files(catalog), revision=current_revision),
        evidence=FakeEvidence(
            evidence.model_copy(
                update={"desired_revision": current_revision, "probes": probes}
            )
        ),
    )

    effective = service.state().effective

    assert effective.current is True
    assert len(effective.probes) == len(probes)


@pytest.mark.parametrize(
    ("probe_id", "updates"),
    [
        ("trustless-b01-a-b02-a", {"result": "DENIED"}),
        ("trust-only-b01-a-b02-a", {"http_status": 200}),
        ("exact-grant-b01-a-b02-a", {"observed_principal": None}),
        ("exact-grant-b01-a-b02-a", {"destination_marker": "b02-b"}),
        ("sibling-denied-b01-a-b02-a", {"source_cluster": "b01-b"}),
        ("revoked-b01-a-b02-a", {"failure_detail": None}),
    ],
)
def test_semantically_invalid_probe_is_never_current(
    catalog: FederationManifestCatalog,
    probe_id: str,
    updates: dict[str, object],
) -> None:
    evidence = _evidence(REV_A)
    probes = [
        probe.model_copy(update=updates) if probe.id == probe_id else probe
        for probe in evidence.probes
    ]
    service, _, _, _ = _service(
        catalog,
        evidence=FakeEvidence(evidence.model_copy(update={"probes": probes})),
    )

    effective = service.state().effective

    assert effective.available is False
    assert effective.current is False
    assert effective.reason == "INVALID"
    assert probe_id in (effective.error or "")


def test_incomplete_probe_matrix_is_never_current(catalog: FederationManifestCatalog) -> None:
    evidence = _evidence(REV_A)
    service, _, _, _ = _service(
        catalog,
        evidence=FakeEvidence(evidence.model_copy(update={"probes": evidence.probes[:-1]})),
    )

    effective = service.state().effective

    assert effective.current is False
    assert effective.reason == "INVALID"
    assert effective.error == "evidence probe IDs do not match a required cumulative stage matrix"


def test_substituted_probe_id_is_never_current(catalog: FederationManifestCatalog) -> None:
    evidence = _evidence(REV_A)
    probes = [
        evidence.probes[0].model_copy(update={"id": "trustless-b01-a-b02-c"}),
        *evidence.probes[1:],
    ]
    service, _, _, _ = _service(
        catalog,
        evidence=FakeEvidence(evidence.model_copy(update={"probes": probes})),
    )

    effective = service.state().effective

    assert effective.current is False
    assert effective.reason == "INVALID"
    assert effective.error == "evidence probe IDs do not match a required cumulative stage matrix"


@pytest.mark.parametrize(
    ("prefix", "replacement_revision"),
    [
        ("trustless-", REV_A),
        ("revoked-", "f" * 40),
        ("sibling-denied-", "e" * 40),
    ],
)
def test_invalid_stage_revision_binding_is_never_current(
    catalog: FederationManifestCatalog,
    prefix: str,
    replacement_revision: str,
) -> None:
    evidence = _evidence(REV_A)
    probes = [
        probe.model_copy(update={"desired_revision": replacement_revision})
        if probe.id.startswith(prefix)
        else probe
        for probe in evidence.probes
    ]
    service, _, _, _ = _service(
        catalog,
        evidence=FakeEvidence(evidence.model_copy(update={"probes": probes})),
    )

    effective = service.state().effective

    assert effective.current is False
    assert effective.reason == "INVALID"
