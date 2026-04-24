from typing import Annotated

from fastapi import APIRouter, Depends
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from portal_api.db import get_session
from portal_api.models import AccessRequestModel, AppModel
from portal_api.schemas import AppRead, CatalogApp

router = APIRouter(prefix="/catalog", tags=["catalog"])
SessionDep = Annotated[Session, Depends(get_session)]


@router.get("", response_model=list[CatalogApp])
def list_catalog(session: SessionDep) -> list[CatalogApp]:
    apps = session.scalars(select(AppModel).order_by(AppModel.cluster, AppModel.name)).all()
    counts = dict(
        session.execute(
            select(AccessRequestModel.callee_app_id, func.count(AccessRequestModel.id)).group_by(
                AccessRequestModel.callee_app_id
            )
        ).all()
    )
    return [
        CatalogApp(
            app=AppRead.model_validate(app),
            status="synced" if app.commit_sha else "pending",
            requested_access_count=counts.get(app.id, 0),
        )
        for app in apps
    ]
