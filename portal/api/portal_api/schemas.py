from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

NameField = Field(pattern=r"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", min_length=1, max_length=63)


class AppCreate(BaseModel):
    name: str = NameField
    owner: str = Field(pattern=r"^[A-Za-z0-9._@-]+$", min_length=3, max_length=128)
    namespace: str = NameField
    cluster: Literal["east", "west"]
    image: str = Field(min_length=3, max_length=255)
    port: int = Field(ge=1, le=65535)
    replicas: int = Field(ge=1, le=10)

    @field_validator("image")
    @classmethod
    def image_must_be_pinned(cls, value: str) -> str:
        image_name = value.rsplit("/", 1)[-1]
        if ":" not in image_name:
            raise ValueError("image must include an explicit tag")
        tag = image_name.rsplit(":", 1)[-1]
        if tag == "latest":
            raise ValueError("image tag must not be latest")
        return value


class AppRead(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    name: str
    owner: str
    namespace: str
    cluster: str
    image: str
    port: int
    replicas: int
    git_path: str
    commit_sha: str
    created_at: datetime
    updated_at: datetime


class GitCommit(BaseModel):
    path: str
    branch: str
    commit_sha: str


class AppCreateResponse(BaseModel):
    app: AppRead
    git: GitCommit
    diff: str


class AppStatus(BaseModel):
    app_id: int
    argocd_app: str
    sync_status: str
    health_status: str
    running: bool
    message: str


class CatalogApp(BaseModel):
    app: AppRead
    status: Literal["synced", "pending"]
    requested_access_count: int


class AccessRequestCreate(BaseModel):
    caller_app_id: int = Field(ge=1)
    callee_app_id: int = Field(ge=1)
    port: int = Field(ge=1, le=65535)
    path: str = Field(default="/", pattern=r"^/.*$", max_length=255)
    required_scopes: str = Field(default="", max_length=512)
    audiences: str = Field(default="", max_length=512)
    methods: str = Field(default="", max_length=128)
    token_mode: Literal["none", "user-jwt", "github-actions"] = "none"
    propagate_user_token: bool = False
    justification: str = Field(min_length=3, max_length=1000)


class AccessRequestDecision(BaseModel):
    comment: str = Field(default="", max_length=1000)


class AccessRequestRead(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    caller_app_id: int
    callee_app_id: int
    port: int
    path: str
    required_scopes: str
    audiences: str
    methods: str
    token_mode: str
    propagate_user_token: bool
    justification: str
    status: str
    decision_comment: str | None
    created_at: datetime
    updated_at: datetime
