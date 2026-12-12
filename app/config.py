"""Environment-driven application configuration."""

import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    """Immutable runtime settings loaded from environment variables."""

    port: int
    log_level: str
    environment: str
    app_version: str
    service_name: str = "devops-task-api"


def load_settings() -> Settings:
    """Load application settings from environment variables with safe defaults."""
    return Settings(
        port=int(os.getenv("PORT", "8080")),
        log_level=os.getenv("LOG_LEVEL", "INFO").upper(),
        environment=os.getenv("ENVIRONMENT", "development"),
        app_version=os.getenv("APP_VERSION", "1.0.0"),
        service_name=os.getenv("SERVICE_NAME", "devops-task-api"),
    )
