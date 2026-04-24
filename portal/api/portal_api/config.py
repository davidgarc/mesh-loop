from functools import lru_cache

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


@lru_cache
def get_settings() -> Settings:
    return Settings()
