"""Federation desired, reconciled, and effective state orchestration."""

from collections.abc import Callable, Mapping
from datetime import UTC, datetime, timedelta

from portal_api.federation_adapters import (
    EvidenceProvider,
    FederationAdapterError,
    FederationRepository,
    ReconciliationProvider,
    RepositoryChange,
    RepositorySnapshot,
)
from portal_api.federation_auth import FederationActor
from portal_api.federation_evidence import validate_probe_matrix
from portal_api.federation_manifests import FederationManifestCatalog, ManifestCatalogError
from portal_api.federation_schemas import (
    DesiredChangeRead,
    DesiredResourceState,
    DesiredSummary,
    EffectiveRead,
    EffectiveReason,
    FederationActionRequest,
    FederationActionResponse,
    FederationStateRead,
    GrantRead,
    OwnerApproval,
    ReconciliationRead,
    TrustRelationshipRead,
)
from portal_api.federation_topology import (
    ARGO_APPLICATIONS,
    DOMAINS,
    GRANTS,
    TRUST_RELATIONSHIPS,
    WORKLOADS,
    ExactGrant,
    TrustRelationship,
)


class FederationServiceError(RuntimeError):
    pass


class FederationNotFound(FederationServiceError):
    pass


class FederationApprovalError(FederationServiceError):
    pass


class FederationConflict(FederationServiceError):
    pass


class FederationService:
    def __init__(
        self,
        repository: FederationRepository,
        reconciliation: ReconciliationProvider,
        evidence: EvidenceProvider,
        manifests: FederationManifestCatalog,
        *,
        evidence_max_age_seconds: int,
        clock: Callable[[], datetime] | None = None,
    ) -> None:
        self._repository = repository
        self._reconciliation = reconciliation
        self._evidence = evidence
        self._manifests = manifests
        self._max_age = timedelta(seconds=evidence_max_age_seconds)
        self._clock = clock or (lambda: datetime.now(UTC))

    def state(self) -> FederationStateRead:
        now = self._clock()
        paths = self._all_paths()
        try:
            snapshot = self._repository.read(paths)
            relationships = self._relationship_reads(snapshot)
            grants = self._grant_reads(snapshot)
            desired = DesiredSummary(
                available=True,
                revision=snapshot.revision,
                observed_at=snapshot.observed_at,
            )
        except (FederationAdapterError, ManifestCatalogError) as exc:
            snapshot = None
            relationships = [self._unavailable_relationship(item) for item in TRUST_RELATIONSHIPS]
            grants = [self._unavailable_grant(item) for item in GRANTS]
            desired = DesiredSummary(
                available=False,
                revision=None,
                observed_at=now,
                error=str(exc),
            )
        reconciliation = self._reconciliation_read(desired.revision, ARGO_APPLICATIONS)
        effective = self._effective_read(desired.revision)
        return FederationStateRead(
            topology_revision="mesh-loop-federation-v1",
            observed_at=now,
            domains=list(DOMAINS),
            workloads=list(WORKLOADS),
            trust_relationships=relationships,
            grants=grants,
            desired=desired,
            reconciliation=reconciliation,
            effective=effective,
        )

    def act(
        self,
        action: str,
        request: FederationActionRequest,
        actor: FederationActor,
    ) -> FederationActionResponse:
        requested_at = self._clock()
        if action in {"trust-bind", "trust-remove"}:
            relationship = self._relationship(request.resource_id)
            self._require_owner(actor, request.resource_id, relationship.owner)
            if action == "trust-remove":
                snapshot = self._transition_snapshot(request.expected_revision)
                if any(item.desired_present is not False for item in self._grant_reads(snapshot)):
                    raise FederationConflict(
                        "revoke every exact grant before removing a trust relationship"
                    )
            bound = action == "trust-bind"
            changes = [
                RepositoryChange(
                    path=path,
                    content=self._manifests.trust_manifest(
                        relationship,
                        cluster,
                        bound=bound,
                    ),
                )
                for cluster, path in zip(
                    relationship.clusters, relationship.runtime_paths, strict=True
                )
            ]
            target_apps = {cluster: ARGO_APPLICATIONS[cluster] for cluster in relationship.clusters}
        elif action in {"grant", "revoke"}:
            grant = self._grant(request.resource_id)
            self._require_owner(actor, request.resource_id, grant.owner)
            if action == "grant":
                snapshot = self._transition_snapshot(request.expected_revision)
                if any(
                    item.desired_bound is not True for item in self._relationship_reads(snapshot)
                ):
                    raise FederationConflict(
                        "both configured trust relationships must be bound before granting access"
                    )
            content = self._manifests.grant_manifest(grant) if action == "grant" else None
            changes = [RepositoryChange(path=path, content=content) for path in grant.runtime_paths]
            target_apps = {cluster: ARGO_APPLICATIONS[cluster] for cluster in grant.clusters}
        else:
            raise FederationNotFound(f"federation action {action} is not configured")

        try:
            commit = self._repository.commit(
                changes,
                message=(
                    f"portal federation {action}: {request.resource_id}; "
                    f"approved-by={actor.subject}"
                ),
                expected_revision=request.expected_revision,
            )
        except FederationAdapterError as exc:
            if "runtime Git advanced" in str(exc):
                raise FederationConflict(str(exc)) from exc
            raise FederationServiceError(str(exc)) from exc
        reconciliation = self._reconciliation_read(commit.revision, target_apps)
        effective = self._effective_read(commit.revision)
        return FederationActionResponse(
            action=action,
            resource_id=request.resource_id,
            requested_at=requested_at,
            approval=OwnerApproval(
                owner=actor.owner,
                approved_by=actor.subject,
                reason=request.reason,
            ),
            desired=DesiredChangeRead(
                changed=commit.changed,
                revision=commit.revision,
                paths=list(commit.paths),
            ),
            reconciliation=reconciliation,
            effective=effective,
        )

    def _transition_snapshot(self, expected_revision: str) -> RepositorySnapshot:
        try:
            snapshot = self._repository.read(self._all_paths())
        except FederationAdapterError as exc:
            raise FederationServiceError(str(exc)) from exc
        if snapshot.revision != expected_revision:
            raise FederationConflict(
                f"runtime Git advanced: expected {expected_revision}, found {snapshot.revision}"
            )
        return snapshot

    def _relationship_reads(self, snapshot: RepositorySnapshot) -> list[TrustRelationshipRead]:
        results = []
        for relationship in TRUST_RELATIONSHIPS:
            actual = [
                snapshot.files[path].content if snapshot.files[path] else None
                for path in relationship.runtime_paths
            ]
            bound = [
                self._manifests.trust_manifest(relationship, cluster, bound=True)
                for cluster in relationship.clusters
            ]
            unbound = [
                self._manifests.trust_manifest(relationship, cluster, bound=False)
                for cluster in relationship.clusters
            ]
            if actual == bound:
                desired_bound = True
                state = DesiredResourceState.present
            elif actual == unbound:
                desired_bound = False
                state = DesiredResourceState.absent
            else:
                desired_bound = None
                state = DesiredResourceState.drifted
            results.append(
                TrustRelationshipRead(
                    id=relationship.id,
                    validator_domain_id=relationship.validator_domain_id,
                    subject_domain_id=relationship.subject_domain_id,
                    owner=relationship.owner,
                    runtime_paths=list(relationship.runtime_paths),
                    desired_bound=desired_bound,
                    desired_state=state,
                )
            )
        return results

    def _grant_reads(self, snapshot: RepositorySnapshot) -> list[GrantRead]:
        results = []
        for grant in GRANTS:
            manifest = self._manifests.grant_manifest(grant)
            actual = [
                snapshot.files[path].content if snapshot.files[path] else None
                for path in grant.runtime_paths
            ]
            if actual == [manifest] * len(actual):
                present = True
                state = DesiredResourceState.present
            elif actual == [None] * len(actual):
                present = False
                state = DesiredResourceState.absent
            else:
                present = None
                state = DesiredResourceState.drifted
            results.append(self._grant_read(grant, present, state))
        return results

    def _reconciliation_read(
        self,
        desired_revision: str | None,
        applications: Mapping[str, str],
    ) -> ReconciliationRead:
        now = self._clock()
        try:
            observations = self._reconciliation.read(applications)
        except FederationAdapterError as exc:
            return ReconciliationRead(
                available=False,
                desired_revision=desired_revision,
                reconciled=False,
                observed_at=now,
                applications=[],
                error=str(exc),
            )
        observations = [
            observation.model_copy(
                update={
                    "matches_desired_revision": (
                        desired_revision is not None and observation.revision == desired_revision
                    )
                }
            )
            for observation in observations
        ]
        reconciled = (
            bool(desired_revision)
            and len(observations) == len(applications)
            and all(
                item.matches_desired_revision
                and item.sync_status == "Synced"
                and item.health_status == "Healthy"
                for item in observations
            )
        )
        return ReconciliationRead(
            available=True,
            desired_revision=desired_revision,
            reconciled=reconciled,
            observed_at=now,
            applications=observations,
        )

    def _effective_read(self, desired_revision: str | None) -> EffectiveRead:
        now = self._clock()
        try:
            evidence = self._evidence.read()
        except FederationAdapterError as exc:
            return self._empty_effective(EffectiveReason.invalid, str(exc))
        if evidence is None:
            return self._empty_effective(EffectiveReason.absent)
        expires = evidence.observed_at + self._max_age
        stale = now > expires
        exact_scope = (
            len(evidence.domains) == len(DOMAINS)
            and {item.domain_id for item in evidence.domains} == {item.id for item in DOMAINS}
            and len(evidence.trust_relationships) == len(TRUST_RELATIONSHIPS)
            and {item.id for item in evidence.trust_relationships}
            == {item.id for item in TRUST_RELATIONSHIPS}
            and len(evidence.grants) == len(GRANTS)
            and {item.id for item in evidence.grants} == {item.id for item in GRANTS}
        )
        probe_error = validate_probe_matrix(evidence.probes, evidence.desired_revision)
        if not exact_scope or probe_error:
            reason = EffectiveReason.invalid
        elif desired_revision is None:
            reason = EffectiveReason.desired_unavailable
        elif stale:
            reason = EffectiveReason.stale
        elif evidence.desired_revision != desired_revision:
            reason = EffectiveReason.revision_mismatch
        else:
            reason = EffectiveReason.current
        return EffectiveRead(
            available=reason != EffectiveReason.invalid,
            current=reason == EffectiveReason.current,
            stale=stale,
            reason=reason,
            evidence_revision=evidence.evidence_revision,
            desired_revision=evidence.desired_revision,
            observed_at=evidence.observed_at,
            expires_at=expires,
            domains=evidence.domains,
            trust_relationships=evidence.trust_relationships,
            grants=evidence.grants,
            probes=evidence.probes,
            error=(
                "evidence resource IDs do not match configured topology"
                if not exact_scope
                else probe_error
            ),
        )

    def _empty_effective(self, reason: EffectiveReason, error: str | None = None) -> EffectiveRead:
        return EffectiveRead(
            available=False,
            current=False,
            stale=False,
            reason=reason,
            evidence_revision=None,
            desired_revision=None,
            observed_at=None,
            expires_at=None,
            domains=[],
            trust_relationships=[],
            grants=[],
            probes=[],
            error=error,
        )

    @staticmethod
    def _relationship(resource_id: str) -> TrustRelationship:
        for item in TRUST_RELATIONSHIPS:
            if item.id == resource_id:
                return item
        raise FederationNotFound(f"trust relationship {resource_id} is not configured")

    @staticmethod
    def _grant(resource_id: str) -> ExactGrant:
        for item in GRANTS:
            if item.id == resource_id:
                return item
        raise FederationNotFound(f"grant {resource_id} is not configured")

    @staticmethod
    def _require_owner(actor: FederationActor, resource_id: str, expected: str) -> None:
        if actor.owner != expected:
            raise FederationApprovalError(
                f"{resource_id} requires approval owned by {expected}"
            )

    @staticmethod
    def _unavailable_relationship(item: TrustRelationship) -> TrustRelationshipRead:
        return TrustRelationshipRead(
            id=item.id,
            validator_domain_id=item.validator_domain_id,
            subject_domain_id=item.subject_domain_id,
            owner=item.owner,
            runtime_paths=list(item.runtime_paths),
            desired_bound=None,
            desired_state=DesiredResourceState.unavailable,
        )

    @staticmethod
    def _grant_read(
        item: ExactGrant,
        present: bool | None,
        state: DesiredResourceState,
    ) -> GrantRead:
        return GrantRead(
            id=item.id,
            source_workload_id=item.source_workload_id,
            destination_workload_id=item.destination_workload_id,
            principal=item.principal,
            destination_selector=dict(item.destination_selector),
            owner=item.owner,
            runtime_paths=list(item.runtime_paths),
            desired_present=present,
            desired_state=state,
        )

    @classmethod
    def _unavailable_grant(cls, item: ExactGrant) -> GrantRead:
        return cls._grant_read(item, None, DesiredResourceState.unavailable)

    @staticmethod
    def _all_paths() -> list[str]:
        return [
            *(path for item in TRUST_RELATIONSHIPS for path in item.runtime_paths),
            *(path for item in GRANTS for path in item.runtime_paths),
        ]
