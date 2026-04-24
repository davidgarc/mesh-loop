FROM python:3.12.12-slim-bookworm

COPY --from=ghcr.io/astral-sh/uv:0.9.28 /uv /uvx /bin/

WORKDIR /app
ENV PATH="/app/.venv/bin:${PATH}" \
    PYTHONUNBUFFERED=1 \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy

COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-cache

COPY portal_api ./portal_api

RUN addgroup --system --gid 65532 mesh-loop \
  && adduser --system --uid 65532 --ingroup mesh-loop mesh-loop \
  && mkdir -p /data \
  && chown -R 65532:65532 /data /app

USER 65532:65532
EXPOSE 8000

CMD ["uvicorn", "portal_api.main:app", "--host", "0.0.0.0", "--port", "8000"]
