from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv

load_dotenv()


@dataclass(frozen=True)
class Config:
    graph_tenant_id: str
    graph_client_id: str
    graph_client_secret: str
    graph_sender_upn: str
    smtp_listen_host: str
    smtp_listen_port: int
    smtp_tls_cert_path: Path
    smtp_tls_key_path: Path
    smtp_users_file: Path


def _require(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        raise RuntimeError(f"Missing required environment variable: {name}")
    return value


def load_config() -> Config:
    return Config(
        graph_tenant_id=_require("GRAPH_TENANT_ID"),
        graph_client_id=_require("GRAPH_CLIENT_ID"),
        graph_client_secret=_require("GRAPH_CLIENT_SECRET"),
        graph_sender_upn=_require("GRAPH_SENDER_UPN"),
        smtp_listen_host=os.environ.get("SMTP_LISTEN_HOST", "0.0.0.0"),
        smtp_listen_port=int(os.environ.get("SMTP_LISTEN_PORT", "587")),
        smtp_tls_cert_path=Path(_require("SMTP_TLS_CERT_PATH")),
        smtp_tls_key_path=Path(_require("SMTP_TLS_KEY_PATH")),
        smtp_users_file=Path(os.environ.get("SMTP_USERS_FILE", "users.yaml")),
    )
