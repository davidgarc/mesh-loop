from datetime import datetime
from enum import StrEnum

from sqlalchemy import DateTime, UniqueConstraint, func
from sqlalchemy.orm import Mapped, mapped_column

from portal_api.db import Base


class AccessRequestStatus(StrEnum):
    pending = "PENDING"
    approved = "APPROVED"
    denied = "DENIED"
    revoked = "REVOKED"


class AppModel(Base):
    __tablename__ = "apps"
    __table_args__ = (UniqueConstraint("cluster", "name", name="uq_apps_cluster_name"),)

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(index=True)
    owner: Mapped[str]
    namespace: Mapped[str]
    cluster: Mapped[str] = mapped_column(index=True)
    image: Mapped[str]
    port: Mapped[int]
    replicas: Mapped[int]
    git_path: Mapped[str]
    commit_sha: Mapped[str]
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        onupdate=func.now(),
    )


class AccessRequestModel(Base):
    __tablename__ = "access_requests"

    id: Mapped[int] = mapped_column(primary_key=True)
    caller_app_id: Mapped[int] = mapped_column(index=True)
    callee_app_id: Mapped[int] = mapped_column(index=True)
    port: Mapped[int]
    path: Mapped[str]
    justification: Mapped[str]
    required_scopes: Mapped[str] = mapped_column(default="")
    audiences: Mapped[str] = mapped_column(default="")
    methods: Mapped[str] = mapped_column(default="")
    token_mode: Mapped[str] = mapped_column(default="none")
    propagate_user_token: Mapped[bool] = mapped_column(default=False)
    status: Mapped[AccessRequestStatus] = mapped_column(default=AccessRequestStatus.pending)
    decision_comment: Mapped[str | None] = mapped_column(default=None)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        onupdate=func.now(),
    )
