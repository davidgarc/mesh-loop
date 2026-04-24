from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from portal_api.db import get_session
from portal_api.models import AccessRequestModel, AppModel
from portal_api.schemas import AccessRequestCreate, AccessRequestRead

router = APIRouter(prefix="/access-requests", tags=["access-requests"])
SessionDep = Annotated[Session, Depends(get_session)]


@router.get("", response_model=list[AccessRequestRead])
def list_access_requests(session: SessionDep) -> list[AccessRequestModel]:
    return list(session.scalars(select(AccessRequestModel).order_by(AccessRequestModel.id)).all())


@router.post("", response_model=AccessRequestRead, status_code=status.HTTP_201_CREATED)
def create_access_request(
    payload: AccessRequestCreate,
    session: SessionDep,
) -> AccessRequestModel:
    app_ids = {payload.caller_app_id, payload.callee_app_id}
    existing_ids = set(session.scalars(select(AppModel.id).where(AppModel.id.in_(app_ids))).all())
    if existing_ids != app_ids:
        raise HTTPException(status_code=404, detail="caller or callee app not found")

    request = AccessRequestModel(
        caller_app_id=payload.caller_app_id,
        callee_app_id=payload.callee_app_id,
        port=payload.port,
        path=payload.path,
        justification=payload.justification,
    )
    session.add(request)
    session.commit()
    session.refresh(request)
    return request
