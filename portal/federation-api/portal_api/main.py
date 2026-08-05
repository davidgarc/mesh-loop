from fastapi import FastAPI

from portal_api.routers import federation

app = FastAPI(title="mesh-loop federation API", version="0.1.0")
app.include_router(federation.router)


@app.get("/healthz", tags=["health"])
def healthz() -> dict[str, str]:
    return {"status": "ok"}
