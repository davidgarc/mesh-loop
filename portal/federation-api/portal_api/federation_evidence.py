"""Semantic validation for revision-bound live federation evidence."""

from dataclasses import dataclass

from portal_api.federation_schemas import EffectiveProbeEvidence

SOURCE_CLUSTERS = ("b01-a", "b01-b")
DESTINATION_CLUSTERS = ("b02-a", "b02-b")
CHECKOUT_PRINCIPAL = "spiffe://b01.mesh.local/ns/checkout/sa/checkout"
CHECKOUT_SIBLING_PRINCIPAL = "spiffe://b01.mesh.local/ns/checkout/sa/checkout-sibling"


@dataclass(frozen=True)
class ProbeStage:
    id: str
    revision_group: str
    result: str
    http_status: int
    principal: str | None
    destination_marker: bool
    failure_detail: str | None


PROBE_STAGES = (
    ProbeStage(
        id="trustless",
        revision_group="trustless",
        result="FAILED",
        http_status=503,
        principal=None,
        destination_marker=False,
        failure_detail="CERTIFICATE_VERIFY_FAILED; B02 app unchanged",
    ),
    ProbeStage(
        id="trust-only",
        revision_group="trust-only",
        result="DENIED",
        http_status=403,
        principal=CHECKOUT_PRINCIPAL,
        destination_marker=False,
        failure_detail="B02 RBAC default-deny; app unchanged",
    ),
    ProbeStage(
        id="exact-grant",
        revision_group="grant",
        result="ALLOWED",
        http_status=200,
        principal=CHECKOUT_PRINCIPAL,
        destination_marker=True,
        failure_detail=None,
    ),
    ProbeStage(
        id="sibling-denied",
        revision_group="grant",
        result="DENIED",
        http_status=403,
        principal=CHECKOUT_SIBLING_PRINCIPAL,
        destination_marker=False,
        failure_detail="B02 RBAC denied sibling identity",
    ),
    ProbeStage(
        id="revoked",
        revision_group="revoked",
        result="DENIED",
        http_status=403,
        principal=CHECKOUT_PRINCIPAL,
        destination_marker=False,
        failure_detail="principal absent from B02 listeners; B02 RBAC denied",
    ),
)

HISTORICAL_REVISION_GROUPS = frozenset({"trustless", "trust-only", "grant"})
CUMULATIVE_STAGE_MATRICES = (
    (("trustless",), "trustless"),
    (("trustless", "trust-only"), "trust-only"),
    (("trustless", "trust-only", "exact-grant", "sibling-denied"), "grant"),
    (
        ("trustless", "trust-only", "exact-grant", "sibling-denied", "revoked"),
        "revoked",
    ),
)


def _expected_probe_ids(stage_ids: tuple[str, ...]) -> frozenset[str]:
    return frozenset(
        f"{stage_id}-{source}-{destination}"
        for stage_id in stage_ids
        for source in SOURCE_CLUSTERS
        for destination in DESTINATION_CLUSTERS
    )


def validate_probe_matrix(
    probes: list[EffectiveProbeEvidence], payload_desired_revision: str
) -> str | None:
    """Validate one exact cumulative P6 matrix through its current live stage."""
    probes_by_id = {probe.id: probe for probe in probes}
    selected_stage_ids: tuple[str, ...] | None = None
    current_revision_group: str | None = None
    for stage_ids, revision_group in CUMULATIVE_STAGE_MATRICES:
        expected_ids = _expected_probe_ids(stage_ids)
        if len(probes) == len(expected_ids) and set(probes_by_id) == expected_ids:
            selected_stage_ids = stage_ids
            current_revision_group = revision_group
            break
    if selected_stage_ids is None or current_revision_group is None:
        return "evidence probe IDs do not match a required cumulative stage matrix"

    active_stages = tuple(stage for stage in PROBE_STAGES if stage.id in selected_stage_ids)
    revision_groups = tuple(dict.fromkeys(stage.revision_group for stage in active_stages))
    revisions: dict[str, set[str]] = {group: set() for group in revision_groups}
    for stage in active_stages:
        for source in SOURCE_CLUSTERS:
            for destination in DESTINATION_CLUSTERS:
                probe_id = f"{stage.id}-{source}-{destination}"
                probe = probes_by_id[probe_id]
                expected_marker = destination if stage.destination_marker else None
                expected = {
                    "source_cluster": source,
                    "destination_cluster": destination,
                    "result": stage.result,
                    "http_status": stage.http_status,
                    "observed_principal": stage.principal,
                    "destination_marker": expected_marker,
                    "failure_detail": stage.failure_detail,
                }
                for field, expected_value in expected.items():
                    if getattr(probe, field) != expected_value:
                        return f"evidence probe {probe_id} has invalid {field}"
                revisions[stage.revision_group].add(probe.desired_revision)

    if any(len(group_revisions) != 1 for group_revisions in revisions.values()):
        return "every probe stage must use one internally consistent desired revision"
    stage_revisions = {group: next(iter(values)) for group, values in revisions.items()}
    if stage_revisions[current_revision_group] != payload_desired_revision:
        return "current probe stage must match the payload desired revision"
    if any(
        stage_revisions[group] == payload_desired_revision
        for group in HISTORICAL_REVISION_GROUPS
        if group in stage_revisions and group != current_revision_group
    ):
        return "prior probe stages must retain historical desired revisions"
    if len(set(stage_revisions.values())) != len(stage_revisions):
        return "cumulative probe stages require distinct revisions"
    return None
