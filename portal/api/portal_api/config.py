from functools import lru_cache
from pathlib import Path

from pydantic import Field, SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    database_url: str = "sqlite:///./portal.db"
    gitea_base_url: str = "http://gitea.local"
    gitea_owner: str = "mesh"
    gitea_repo: str = "gitops"
    gitea_branch: str = "main"
    gitea_token: SecretStr | None = Field(default=None)
    federation_gitea_repo: str = "federation"
    federation_gitea_branch: str = "main"
    federation_trust_manifest_dir: Path | None = None
    federation_evidence_namespace: str = "federation-evidence"
    federation_evidence_configmap: str = "federation-effective-state"
    federation_evidence_key: str = "state.json"
    federation_evidence_max_age_seconds: int = Field(default=300, ge=30, le=3600)


@lru_cache
def get_settings() -> Settings:
    return Settings()
