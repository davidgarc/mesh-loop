from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

from fastapi import FastAPI

from portal_api.db import init_db
from portal_api.routers import access_requests, apps, catalog, federation


@asynccontextmanager
async def lifespan(_: FastAPI) -> AsyncIterator[None]:
    init_db()
    yield


app = FastAPI(title="mesh-loop portal API", version="0.1.0", lifespan=lifespan)
app.include_router(apps.router)
app.include_router(access_requests.router)
app.include_router(catalog.router)
app.include_router(federation.router)


@app.get("/healthz", tags=["health"])
def healthz() -> dict[str, str]:
    return {"status": "ok"}
