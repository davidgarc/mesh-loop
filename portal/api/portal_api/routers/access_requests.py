from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Response, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from portal_api.config import Settings, get_settings
from portal_api.db import get_session
from portal_api.gitea import GiteaClient, GiteaClientError
from portal_api.kubernetes import InClusterKubernetesClient, KubernetesClientError
from portal_api.models import AccessRequestModel, AccessRequestStatus, AppModel
from portal_api.schemas import AccessRequestCreate, AccessRequestDecision, AccessRequestRead
from portal_api.templates import mesh_policy_git_path, render_authorization_policy

router = APIRouter(prefix="/access-requests", tags=["access-requests"])
SessionDep = Annotated[Session, Depends(get_session)]
SettingsDep = Annotated[Settings, Depends(get_settings)]


@router.get("", response_model=list[AccessRequestRead])
def list_access_requests(session: SessionDep) -> list[AccessRequestModel]:
    return list(session.scalars(select(AccessRequestModel).order_by(AccessRequestModel.id)).all())


@router.post("", response_model=AccessRequestRead, status_code=status.HTTP_201_CREATED)
def create_access_request(
    payload: AccessRequestCreate,
    session: SessionDep,
    response: Response,
) -> AccessRequestModel:
    if payload.caller_app_id == payload.callee_app_id:
        raise HTTPException(status_code=400, detail="caller and callee must be different apps")

    app_ids = {payload.caller_app_id, payload.callee_app_id}
    existing_ids = set(session.scalars(select(AppModel.id).where(AppModel.id.in_(app_ids))).all())
    if existing_ids != app_ids:
        raise HTTPException(status_code=404, detail="caller or callee app not found")

    active_duplicate = session.scalars(
        select(AccessRequestModel)
        .where(
            AccessRequestModel.caller_app_id == payload.caller_app_id,
            AccessRequestModel.callee_app_id == payload.callee_app_id,
            AccessRequestModel.port == payload.port,
            AccessRequestModel.path == payload.path,
            AccessRequestModel.required_scopes == payload.required_scopes,
            AccessRequestModel.audiences == payload.audiences,
            AccessRequestModel.methods == payload.methods,
            AccessRequestModel.token_mode == payload.token_mode,
            AccessRequestModel.status.in_(
                [AccessRequestStatus.pending, AccessRequestStatus.approved]
            ),
        )
        .order_by(AccessRequestModel.id.desc())
    ).first()
    if active_duplicate is not None:
        response.status_code = status.HTTP_200_OK
        return active_duplicate

    request = AccessRequestModel(
        caller_app_id=payload.caller_app_id,
        callee_app_id=payload.callee_app_id,
        port=payload.port,
        path=payload.path,
        required_scopes=payload.required_scopes,
        audiences=payload.audiences,
        methods=payload.methods,
        token_mode=payload.token_mode,
        propagate_user_token=payload.propagate_user_token,
        justification=payload.justification,
    )
    session.add(request)
    session.commit()
    session.refresh(request)
    return request


@router.post("/{request_id}/approve", response_model=AccessRequestRead)
def approve_access_request(
    request_id: int,
    payload: AccessRequestDecision,
    session: SessionDep,
    settings: SettingsDep,
) -> AccessRequestModel:
    request = _get_access_request(session, request_id)
    if request.status in {AccessRequestStatus.denied, AccessRequestStatus.revoked}:
        raise HTTPException(
            status_code=409,
            detail=f"cannot approve a {request.status.value.lower()} request",
        )

    caller, callee = _get_request_apps(session, request)
    callee_targets = _callee_targets(session, callee)
    comment = payload.comment.strip() or "Approved through mesh-loop portal"
    gitea = GiteaClient(settings)

    try:
        for target in callee_targets:
            policy = render_authorization_policy(
                request_id=request.id,
                caller=caller,
                callee=target,
                port=request.port,
                path=request.path,
                required_scopes=request.required_scopes,
                audiences=request.audiences,
                methods=request.methods,
                token_mode=request.token_mode,
                decision_comment=comment,
            )
            gitea.upsert_file(
                path=mesh_policy_git_path(caller, target),
                text=policy,
                message=(
                    f"phase-9: approve access request {request.id}"
                    f" ({target.name} on {target.cluster})"
                ),
            )
    except GiteaClientError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    request.status = AccessRequestStatus.approved
    request.decision_comment = comment
    session.commit()
    session.refresh(request)
    _refresh_mesh_policy_applications(callee_targets)
    return request


@router.post("/{request_id}/deny", response_model=AccessRequestRead)
def deny_access_request(
    request_id: int,
    payload: AccessRequestDecision,
    session: SessionDep,
) -> AccessRequestModel:
    request = _get_access_request(session, request_id)
    if request.status != AccessRequestStatus.pending:
        raise HTTPException(
            status_code=409,
            detail=f"only pending requests can be denied; request is {request.status.value}",
        )

    comment = payload.comment.strip()
    if not comment:
        raise HTTPException(status_code=400, detail="deny requires a comment")

    request.status = AccessRequestStatus.denied
    request.decision_comment = comment
    session.commit()
    session.refresh(request)
    return request


@router.post("/{request_id}/revoke", response_model=AccessRequestRead)
def revoke_access_request(
    request_id: int,
    payload: AccessRequestDecision,
    session: SessionDep,
    settings: SettingsDep,
) -> AccessRequestModel:
    request = _get_access_request(session, request_id)
    if request.status == AccessRequestStatus.revoked:
        return request
    if request.status != AccessRequestStatus.approved:
        raise HTTPException(
            status_code=409,
            detail=f"only approved requests can be revoked; request is {request.status.value}",
        )

    caller, callee = _get_request_apps(session, request)
    callee_targets = _callee_targets(session, callee)
    comment = payload.comment.strip() or "Revoked through mesh-loop portal"
    gitea = GiteaClient(settings)

    try:
        for target in callee_targets:
            gitea.delete_file(
                path=mesh_policy_git_path(caller, target),
                message=(
                    f"phase-9: revoke access request {request.id}"
                    f" ({target.name} on {target.cluster})"
                ),
            )
    except GiteaClientError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    request.status = AccessRequestStatus.revoked
    request.decision_comment = comment
    session.commit()
    session.refresh(request)
    _refresh_mesh_policy_applications(callee_targets)
    return request


def _get_access_request(session: Session, request_id: int) -> AccessRequestModel:
    request = session.get(AccessRequestModel, request_id)
    if request is None:
        raise HTTPException(status_code=404, detail="access request not found")
    return request


def _get_request_apps(
    session: Session,
    request: AccessRequestModel,
) -> tuple[AppModel, AppModel]:
    caller = session.get(AppModel, request.caller_app_id)
    callee = session.get(AppModel, request.callee_app_id)
    if caller is None or callee is None:
        raise HTTPException(status_code=404, detail="caller or callee app not found")
    return caller, callee


def _callee_targets(session: Session, callee: AppModel) -> list[AppModel]:
    """All AppModel rows for the same logical service (same name + namespace).

    Mirrors the access-request decision across every cluster the callee runs in,
    so a single approval grants the caller through the global service rather
    than only the cluster the requester happened to pick in the UI.
    """
    targets = list(
        session.scalars(
            select(AppModel)
            .where(AppModel.name == callee.name, AppModel.namespace == callee.namespace)
            .order_by(AppModel.cluster)
        ).all()
    )
    return targets or [callee]


def _refresh_mesh_policy_applications(targets: list[AppModel]) -> None:
    try:
        client = InClusterKubernetesClient()
        client.request_applicationset_refresh("mesh-loop-policies")
        for target in targets:
            client.request_application_refresh(f"mesh-policy-{target.cluster}-{target.name}")
    except KubernetesClientError:
        pass
