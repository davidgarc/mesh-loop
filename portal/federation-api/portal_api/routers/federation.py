"""HTTP routes for the standalone federation API."""

from typing import Annotated, Literal

from fastapi import APIRouter, Depends, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from portal_api.config import Settings, get_settings
from portal_api.federation_adapters import (
    FederationAdapterError,
    GiteaFederationRepository,
    ManagementEvidenceProvider,
    ManagementKubernetesFederationProvider,
)
from portal_api.federation_auth import (
    FederationActor,
    FederationAuthenticationError,
    FederationAuthorizationConfigError,
    authenticate_federation_actor,
)
from portal_api.federation_manifests import FederationManifestCatalog, ManifestCatalogError
from portal_api.federation_schemas import (
    FederationActionRequest,
    FederationActionResponse,
    FederationStateRead,
)
from portal_api.federation_service import (
    FederationApprovalError,
    FederationConflict,
    FederationNotFound,
    FederationService,
    FederationServiceError,
)

router = APIRouter(prefix="/federation", tags=["federation"])


def _service_from_settings(settings: Settings) -> FederationService:
    management = ManagementKubernetesFederationProvider(settings)
    return FederationService(
        GiteaFederationRepository(settings),
        management,
        ManagementEvidenceProvider(management),
        FederationManifestCatalog(settings.federation_trust_manifest_dir),
        evidence_max_age_seconds=settings.federation_evidence_max_age_seconds,
    )


def get_federation_service(
    settings: Annotated[Settings, Depends(get_settings)],
) -> FederationService:
    try:
        return _service_from_settings(settings)
    except (FederationAdapterError, ManifestCatalogError) as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc


ServiceDep = Annotated[FederationService, Depends(get_federation_service)]
bearer = HTTPBearer(auto_error=False)


def get_federation_actor(
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
    settings: Annotated[Settings, Depends(get_settings)],
) -> FederationActor:
    if credentials is None or credentials.scheme.lower() != "bearer":
        raise HTTPException(
            status_code=401,
            detail="federation approver authentication is required",
            headers={"WWW-Authenticate": "Bearer"},
        )
    try:
        return authenticate_federation_actor(credentials.credentials, settings)
    except FederationAuthenticationError as exc:
        raise HTTPException(
            status_code=401,
            detail=str(exc),
            headers={"WWW-Authenticate": "Bearer"},
        ) from exc
    except FederationAuthorizationConfigError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc


ActorDep = Annotated[FederationActor, Depends(get_federation_actor)]


@router.get("/state", response_model=FederationStateRead)
def get_federation_state(service: ServiceDep) -> FederationStateRead:
    return service.state()


def _act(
    action: Literal["trust-bind", "trust-remove", "grant", "revoke"],
    payload: FederationActionRequest,
    service: FederationService,
    actor: FederationActor,
) -> FederationActionResponse:
    try:
        return service.act(action, payload, actor)
    except FederationNotFound as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except FederationApprovalError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except FederationConflict as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except (FederationServiceError, ManifestCatalogError) as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc


@router.post("/actions/trust-bind", response_model=FederationActionResponse)
def bind_trust(
    payload: FederationActionRequest,
    service: ServiceDep,
    actor: ActorDep,
) -> FederationActionResponse:
    return _act("trust-bind", payload, service, actor)


@router.post("/actions/trust-remove", response_model=FederationActionResponse)
def remove_trust(
    payload: FederationActionRequest,
    service: ServiceDep,
    actor: ActorDep,
) -> FederationActionResponse:
    return _act("trust-remove", payload, service, actor)


@router.post("/actions/grant", response_model=FederationActionResponse)
def grant(
    payload: FederationActionRequest,
    service: ServiceDep,
    actor: ActorDep,
) -> FederationActionResponse:
    return _act("grant", payload, service, actor)


@router.post("/actions/revoke", response_model=FederationActionResponse)
def revoke(
    payload: FederationActionRequest,
    service: ServiceDep,
    actor: ActorDep,
) -> FederationActionResponse:
    return _act("revoke", payload, service, actor)
