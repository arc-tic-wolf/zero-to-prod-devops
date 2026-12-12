"""FastAPI web service with Prometheus metrics, JSON logs and graceful SIGTERM shutdown."""

import logging
import signal
import time
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any

import uvicorn
from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

from app.config import Settings, load_settings
from app.logging_config import configure_logging
from app.metrics import (
    HTTP_ERRORS_TOTAL,
    HTTP_REQUEST_DURATION_SECONDS,
    HTTP_REQUESTS_TOTAL,
)


def _route_label(request: Request) -> str:
    """Return a bounded route template to prevent high-cardinality Prometheus labels."""
    route = request.scope.get("route")
    if route is not None and hasattr(route, "path"):
        return str(route.path)
    return "unmatched"


def create_app(settings: Settings | None = None) -> FastAPI:
    """Application factory for clean testing and runtime configuration."""
    cfg = settings or load_settings()
    logger = configure_logging(
        level=cfg.log_level,
        service=cfg.service_name,
        environment=cfg.environment,
    )

    @asynccontextmanager
    async def lifespan(application: FastAPI) -> AsyncIterator[None]:
        application.state.shutting_down = False
        logger.info(
            "Application starting on port %s (version=%s, environment=%s)",
            cfg.port,
            cfg.app_version,
            cfg.environment,
        )
        yield
        application.state.shutting_down = True
        logger.info("Graceful shutdown complete")

    application = FastAPI(
        title="DevOps Task Service",
        version=cfg.app_version,
        lifespan=lifespan,
    )
    application.state.settings = cfg
    application.state.shutting_down = False

    @application.middleware("http")
    async def observability_middleware(request: Request, call_next: Any) -> Response:
        start = time.perf_counter()
        response: Response | None = None
        status_code = 500
        try:
            response = await call_next(request)
            status_code = response.status_code
            return response
        except Exception as exc:
            logger.exception(
                "Unhandled exception while processing request",
                extra={
                    "method": request.method,
                    "path": request.url.path,
                    "status_code": 500,
                    "error": str(exc),
                },
            )
            raise
        finally:
            duration_s = time.perf_counter() - start
            path_label = _route_label(request)

            if request.url.path != "/metrics":
                HTTP_REQUESTS_TOTAL.labels(
                    method=request.method,
                    path=path_label,
                    status_code=str(status_code),
                ).inc()
                HTTP_REQUEST_DURATION_SECONDS.labels(
                    method=request.method,
                    path=path_label,
                ).observe(duration_s)
                if status_code >= 400:
                    HTTP_ERRORS_TOTAL.labels(
                        method=request.method,
                        path=path_label,
                        status_code=str(status_code),
                    ).inc()

                log_fn = logger.error if status_code >= 500 else logger.info
                log_fn(
                    "HTTP request completed",
                    extra={
                        "method": request.method,
                        "path": request.url.path,
                        "status_code": status_code,
                        "duration_ms": round(duration_s * 1000, 2),
                        "client_ip": request.client.host if request.client else "unknown",
                    },
                )

    @application.get("/")
    async def root() -> dict[str, str]:
        return {
            "message": "Hello from DevOps Task!",
            "status": "running",
            "version": cfg.app_version,
        }

    @application.get("/health")
    async def health() -> JSONResponse:
        if getattr(application.state, "shutting_down", False):
            return JSONResponse(
                status_code=503,
                content={
                    "status": "shutting_down",
                    "environment": cfg.environment,
                    "version": cfg.app_version,
                },
            )
        return JSONResponse(
            status_code=200,
            content={
                "status": "healthy",
                "environment": cfg.environment,
                "version": cfg.app_version,
            },
        )

    @application.get("/metrics")
    async def metrics() -> Response:
        return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)

    @application.get("/simulate-error")
    async def simulate_error() -> JSONResponse:
        """Controlled 500 endpoint for testing observability alerts and log correlation."""
        logger.error(
            "Simulated upstream dependency failure",
            extra={
                "method": "GET",
                "path": "/simulate-error",
                "status_code": 500,
                "error": "upstream_timeout: database connection pool exhausted",
            },
        )
        return JSONResponse(
            status_code=500,
            content={"detail": "Simulated upstream dependency failure"},
        )

    return application


app = create_app()


def _install_sigterm_handler(server: uvicorn.Server, application: FastAPI) -> None:
    """Mark readiness unhealthy immediately on SIGTERM while Uvicorn drains active requests."""
    original_handler = server.handle_exit

    def _graceful_exit(sig: int, frame: Any) -> None:
        application.state.shutting_down = True
        logging.getLogger(application.state.settings.service_name).warning(
            "Received signal %s; marking /health unhealthy and draining in-flight requests",
            sig,
        )
        original_handler(sig, frame)

    server.handle_exit = _graceful_exit  # type: ignore[method-assign]


def main() -> None:
    """Run Uvicorn server with graceful SIGTERM handling."""
    cfg = app.state.settings
    config = uvicorn.Config(
        app=app,
        host="0.0.0.0",
        port=cfg.port,
        access_log=False,
        log_config=None,
        timeout_graceful_shutdown=15,
    )
    server = uvicorn.Server(config)
    _install_sigterm_handler(server, app)
    signal.signal(signal.SIGTERM, server.handle_exit)
    server.run()


if __name__ == "__main__":
    main()
