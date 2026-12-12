# syntax=docker/dockerfile:1.7

# ---- Stage 1: Builder ----
FROM python:3.12.8-alpine3.21 AS builder

WORKDIR /build

COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

# ---- Stage 2: Minimal Runtime ----
FROM python:3.12.8-alpine3.21 AS runtime

ARG APP_VERSION=1.0.0
ARG GIT_SHA=dev

LABEL org.opencontainers.image.title="zero-to-prod-devops" \
      org.opencontainers.image.description="Production-ready FastAPI web service with Prometheus metrics and structured JSON logging" \
      org.opencontainers.image.source="https://github.com/arc-tic-wolf/zero-to-prod-devops" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.licenses="MIT"

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=8080 \
    LOG_LEVEL=INFO \
    ENVIRONMENT=production \
    APP_VERSION=${APP_VERSION}

WORKDIR /app

# Create non-root user and group and apply Alpine security patches
RUN apk upgrade --no-cache \
    && addgroup -S -g 10001 appgroup \
    && adduser -S -u 10001 -G appgroup -h /app -s /sbin/nologin appuser

# Copy only installed runtime packages and application code
COPY --from=builder /install /usr/local
COPY --chown=appuser:appgroup app/ ./app/

USER appuser

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import os, urllib.request; urllib.request.urlopen(f'http://127.0.0.1:{os.getenv(\"PORT\", \"8080\")}/health', timeout=3)" || exit 1

CMD ["python", "-m", "app.main"]
