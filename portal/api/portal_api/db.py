from collections.abc import Generator

from sqlalchemy import create_engine, select
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

from portal_api.config import get_settings


class Base(DeclarativeBase):
    pass


settings = get_settings()
connect_args = {"check_same_thread": False} if settings.database_url.startswith("sqlite") else {}
engine = create_engine(settings.database_url, connect_args=connect_args)
SessionLocal = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)


def init_db() -> None:
    from portal_api.models import AppModel

    Base.metadata.create_all(bind=engine)
    seed_sample_apps(AppModel)


def seed_sample_apps(app_model: type) -> None:
    sample_apps = [
        {
            "name": "checkout",
            "owner": "team-commerce",
            "namespace": "checkout",
            "cluster": "east",
            "image": "mesh-loop/checkout:0.1.0",
            "port": 8080,
            "replicas": 1,
        },
        {
            "name": "pricing",
            "owner": "team-pricing",
            "namespace": "pricing",
            "cluster": "east",
            "image": "mesh-loop/pricing:0.1.0",
            "port": 8080,
            "replicas": 1,
        },
        {
            "name": "inventory",
            "owner": "team-fulfillment",
            "namespace": "inventory",
            "cluster": "east",
            "image": "mesh-loop/inventory:0.1.0",
            "port": 8080,
            "replicas": 1,
        },
        {
            "name": "pricing",
            "owner": "team-pricing",
            "namespace": "pricing",
            "cluster": "west",
            "image": "mesh-loop/pricing:0.1.0",
            "port": 8080,
            "replicas": 1,
        },
        {
            "name": "inventory",
            "owner": "team-fulfillment",
            "namespace": "inventory",
            "cluster": "west",
            "image": "mesh-loop/inventory:0.1.0",
            "port": 8080,
            "replicas": 1,
        },
    ]

    with SessionLocal() as session:
        for sample in sample_apps:
            existing = session.scalar(
                select(app_model).where(
                    app_model.cluster == sample["cluster"],
                    app_model.name == sample["name"],
                )
            )
            if existing is not None:
                continue

            session.add(
                app_model(
                    **sample,
                    git_path=f"apps/{sample['cluster']}/{sample['name']}/app.yaml",
                    commit_sha="seeded-from-gitops",
                )
            )
        session.commit()


def get_session() -> Generator[Session]:
    with SessionLocal() as session:
        yield session
