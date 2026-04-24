from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from portal_api.config import Settings, get_settings
from portal_api.db import get_session
from portal_api.gitea import GiteaClient, GiteaClientError
from portal_api.kubernetes import InClusterKubernetesClient, KubernetesClientError
from portal_api.models import AppModel
from portal_api.schemas import AppCreate, AppCreateResponse, AppRead, AppStatus, GitCommit
from portal_api.templates import app_git_path, render_app_manifest, render_diff

router = APIRouter(prefix="/apps", tags=["apps"])
SessionDep = Annotated[Session, Depends(get_session)]
SettingsDep = Annotated[Settings, Depends(get_settings)]


@router.get("", response_model=list[AppRead])
def list_apps(session: SessionDep) -> list[AppModel]:
    return list(session.scalars(select(AppModel).order_by(AppModel.cluster, AppModel.name)).all())


@router.get("/{app_id}/status", response_model=AppStatus)
def get_app_status(app_id: int, session: SessionDep) -> AppStatus:
    app_model = session.get(AppModel, app_id)
    if app_model is None:
        raise HTTPException(status_code=404, detail="app not found")

    argocd_app = f"app-{app_model.cluster}-{app_model.name}"
    try:
        status_payload = InClusterKubernetesClient().get_argocd_application_status(argocd_app)
    except KubernetesClientError as exc:
        return AppStatus(
            app_id=app_model.id,
            argocd_app=argocd_app,
            sync_status="Unknown",
            health_status="Unknown",
            running=False,
            message=str(exc),
        )

    return AppStatus(
        app_id=app_model.id,
        argocd_app=argocd_app,
        sync_status=status_payload.sync_status,
        health_status=status_payload.health_status,
        running=status_payload.running,
        message=status_payload.message,
    )


@router.post("", response_model=AppCreateResponse, status_code=status.HTTP_201_CREATED)
def create_app(
    payload: AppCreate,
    session: SessionDep,
    settings: SettingsDep,
) -> AppCreateResponse:
    path = app_git_path(payload)
    manifest = render_app_manifest(payload)

    try:
        client = GiteaClient(settings)
        existing_file = client.get_file(path)
        commit = client.upsert_file(
            path=path,
            text=manifest,
            message=f"phase-7: onboard {payload.cluster}/{payload.name}",
        )
    except GiteaClientError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    try:
        InClusterKubernetesClient().request_applicationset_refresh()
    except KubernetesClientError:
        pass

    app_model = session.scalar(
        select(AppModel).where(AppModel.cluster == payload.cluster, AppModel.name == payload.name)
    )
    if app_model is None:
        app_model = AppModel(
            name=payload.name,
            owner=payload.owner,
            namespace=payload.namespace,
            cluster=payload.cluster,
            image=payload.image,
            port=payload.port,
            replicas=payload.replicas,
            git_path=path,
            commit_sha=commit.commit_sha,
        )
        session.add(app_model)
    else:
        app_model.owner = payload.owner
        app_model.namespace = payload.namespace
        app_model.image = payload.image
        app_model.port = payload.port
        app_model.replicas = payload.replicas
        app_model.git_path = path
        app_model.commit_sha = commit.commit_sha

    session.commit()
    session.refresh(app_model)

    return AppCreateResponse(
        app=AppRead.model_validate(app_model),
        git=GitCommit(path=commit.path, branch=commit.branch, commit_sha=commit.commit_sha),
        diff=render_diff(path, None if existing_file is None else existing_file.text, manifest),
    )
