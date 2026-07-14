from __future__ import annotations

import logging
import ssl
from pathlib import Path

from aiosmtpd.controller import Controller
from aiosmtpd.smtp import SMTP, AuthResult, Envelope, LoginPassword, Session

from .auth import UserStore
from .graph_client import GraphMailClient, GraphSendError

logger = logging.getLogger(__name__)


class RelayHandler:
    """aiosmtpd message handler: forwards accepted mail to Graph API.

    Authentication itself is enforced by aiosmtpd (auth_required=True in
    build_controller), so by the time handle_DATA runs the session is
    already authenticated.
    """

    def __init__(self, graph_client: GraphMailClient):
        self._graph_client = graph_client

    async def handle_DATA(self, server: SMTP, session: Session, envelope: Envelope) -> str:
        try:
            await self._graph_client.send_mime(envelope.original_content)
        except GraphSendError:
            logger.exception(
                "Graph relay failed for message from %s", envelope.mail_from
            )
            return "451 Requested action aborted: relay to Microsoft 365 failed"
        return "250 Message accepted for delivery"


def make_authenticator(user_store: UserStore):
    def authenticate(
        server: SMTP,
        session: Session,
        envelope: Envelope,
        mechanism: str,
        auth_data,
    ) -> AuthResult:
        if mechanism not in ("LOGIN", "PLAIN") or not isinstance(auth_data, LoginPassword):
            return AuthResult(success=False, handled=False)

        username = auth_data.login.decode()
        password = auth_data.password.decode()
        if user_store.verify(username, password):
            return AuthResult(success=True, auth_data=auth_data)

        logger.warning("Rejected SMTP AUTH for user %r", username)
        return AuthResult(success=False, handled=False)

    return authenticate


def build_tls_context(cert_path: Path, key_path: Path) -> ssl.SSLContext:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certfile=str(cert_path), keyfile=str(key_path))
    return context


def build_controller(
    *,
    host: str,
    port: int,
    tls_cert_path: Path,
    tls_key_path: Path,
    user_store: UserStore,
    graph_client: GraphMailClient,
) -> Controller:
    tls_context = build_tls_context(tls_cert_path, tls_key_path)
    handler = RelayHandler(graph_client)
    return Controller(
        handler,
        hostname=host,
        port=port,
        tls_context=tls_context,
        auth_required=True,
        auth_require_tls=True,
        authenticator=make_authenticator(user_store),
    )
