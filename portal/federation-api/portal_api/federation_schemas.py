"""Public request and response models for the standalone federation API."""

from datetime import datetime
from enum import StrEnum
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field


def _camel(value: str) -> str:
    head, *tail = value.split("_")
    return head + "".join(part.title() for part in tail)


class FederationModel(BaseModel):
    model_config = ConfigDict(alias_generator=_camel, populate_by_name=True, extra="forbid")


Sha = Annotated[str, Field(pattern=r"^[0-9a-f]{40,64}$")]


class DomainRead(FederationModel):
    id: str
    display_name: str
    trust_domain: str
    clusters: list[str]
    owner: str


class WorkloadRead(FederationModel):
    id: str
    domain_id: str
    name: str
    namespace: str
    service_account: str
    spiffe_id: str
    clusters: list[str]
    owner: str
    service_hosts: list[str]


class DesiredResourceState(StrEnum):
    present = "PRESENT"
    absent = "ABSENT"
    drifted = "DRIFTED"
    unavailable = "UNAVAILABLE"


class TrustRelationshipRead(FederationModel):
    id: str
    validator_domain_id: str
    subject_domain_id: str
    owner: str
    runtime_paths: list[str]
    desired_bound: bool | None
    desired_state: DesiredResourceState


class GrantRead(FederationModel):
    id: str
    source_workload_id: str
    destination_workload_id: str
    principal: str
    destination_selector: dict[str, str]
    owner: str
    runtime_paths: list[str]
    desired_present: bool | None
    desired_state: DesiredResourceState


class DesiredSummary(FederationModel):
    available: bool
    revision: str | None
    observed_at: datetime
    error: str | None = None


class ApplicationReconciliation(FederationModel):
    name: str
    cluster: str
    revision: str | None
    sync_status: str
    health_status: str
    matches_desired_revision: bool


class ReconciliationRead(FederationModel):
    available: bool
    desired_revision: str | None
    reconciled: bool
    observed_at: datetime
    applications: list[ApplicationReconciliation]
    error: str | None = None


class EffectiveReason(StrEnum):
    current = "CURRENT"
    absent = "ABSENT"
    stale = "STALE"
    revision_mismatch = "REVISION_MISMATCH"
    desired_unavailable = "DESIRED_UNAVAILABLE"
    invalid = "INVALID"


class EffectiveDomainEvidence(FederationModel):
    domain_id: str
    root_fingerprints: list[str]


class EffectiveTrustEvidence(FederationModel):
    id: str
    bound: bool
    validator_root_fingerprints: list[str]


class EffectiveGrantEvidence(FederationModel):
    id: str
    enforced: bool
    observed_principal: str | None


class EffectiveProbeEvidence(FederationModel):
    id: str
    desired_revision: Sha
    evidence_revision: str
    result: Literal["ALLOWED", "DENIED", "UNROUTABLE", "FAILED"]
    http_status: int | None = Field(default=None, ge=100, le=599)
    observed_principal: str | None
    source_cluster: str
    destination_cluster: str
    destination_marker: str | None = None
    failure_detail: str | None = None


class EffectiveEvidencePayload(FederationModel):
    schema_version: Literal["mesh-loop.federation.evidence/v1"]
    evidence_revision: str
    desired_revision: Sha
    observed_at: AwareDatetime
    domains: list[EffectiveDomainEvidence]
    trust_relationships: list[EffectiveTrustEvidence]
    grants: list[EffectiveGrantEvidence]
    probes: list[EffectiveProbeEvidence]


class EffectiveRead(FederationModel):
    available: bool
    current: bool
    stale: bool
    reason: EffectiveReason
    evidence_revision: str | None
    desired_revision: str | None
    observed_at: datetime | None
    expires_at: datetime | None
    domains: list[EffectiveDomainEvidence]
    trust_relationships: list[EffectiveTrustEvidence]
    grants: list[EffectiveGrantEvidence]
    probes: list[EffectiveProbeEvidence]
    error: str | None = None


class FederationStateRead(FederationModel):
    topology_revision: Literal["mesh-loop-federation-v1"]
    observed_at: datetime
    domains: list[DomainRead]
    workloads: list[WorkloadRead]
    trust_relationships: list[TrustRelationshipRead]
    grants: list[GrantRead]
    desired: DesiredSummary
    reconciliation: ReconciliationRead
    effective: EffectiveRead


class OwnerApproval(FederationModel):
    owner: str = Field(min_length=3, max_length=128)
    approved_by: str = Field(min_length=3, max_length=128)
    reason: str = Field(min_length=3, max_length=1000)


class FederationActionRequest(FederationModel):
    resource_id: str = Field(pattern=r"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", max_length=128)
    expected_revision: Sha
    reason: str = Field(min_length=3, max_length=1000)


class DesiredChangeRead(FederationModel):
    changed: bool
    revision: Sha
    paths: list[str]


class FederationActionResponse(FederationModel):
    action: Literal["trust-bind", "trust-remove", "grant", "revoke"]
    resource_id: str
    requested_at: datetime
    approval: OwnerApproval
    desired: DesiredChangeRead
    reconciliation: ReconciliationRead
    effective: EffectiveRead
