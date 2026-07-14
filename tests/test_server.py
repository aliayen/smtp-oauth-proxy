from __future__ import annotations

import smtplib
import ssl
from unittest.mock import AsyncMock

import pytest

from smtp_oauth_proxy.auth import UserStore, hash_password
from smtp_oauth_proxy.server import build_controller


@pytest.fixture
def relay(self_signed_cert, free_port):
    cert_path, key_path = self_signed_cert
    user_store = UserStore({"app1": hash_password("s3cret-pw")})
    graph_client = AsyncMock()
    graph_client.send_mime = AsyncMock(return_value=None)

    controller = build_controller(
        host="127.0.0.1",
        port=free_port,
        tls_cert_path=cert_path,
        tls_key_path=key_path,
        user_store=user_store,
        graph_client=graph_client,
    )
    controller.start()
    try:
        yield free_port, graph_client
    finally:
        controller.stop()


def _client_tls_context() -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    return ctx


def test_unauthenticated_mail_from_is_rejected(relay):
    port, _graph_client = relay
    with smtplib.SMTP("127.0.0.1", port, timeout=5) as smtp:
        smtp.starttls(context=_client_tls_context())
        smtp.ehlo()
        code, _ = smtp.mail("sender@example.com")
        assert code == 530


def test_wrong_password_is_rejected(relay):
    port, _graph_client = relay
    with smtplib.SMTP("127.0.0.1", port, timeout=5) as smtp:
        smtp.starttls(context=_client_tls_context())
        smtp.ehlo()
        with pytest.raises(smtplib.SMTPAuthenticationError) as exc_info:
            smtp.login("app1", "wrong-password")
        assert exc_info.value.smtp_code == 535


def test_authenticated_send_relays_via_graph_client(relay):
    port, graph_client = relay
    with smtplib.SMTP("127.0.0.1", port, timeout=5) as smtp:
        smtp.starttls(context=_client_tls_context())
        smtp.ehlo()
        smtp.login("app1", "s3cret-pw")
        refused = smtp.sendmail(
            "sender@example.com",
            ["dest@example.com"],
            "Subject: Test\r\n\r\nHello world\r\n",
        )
        assert refused == {}

    graph_client.send_mime.assert_awaited_once()
