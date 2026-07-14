from __future__ import annotations

import asyncio
import base64
import logging
from email import message_from_bytes
from email.message import EmailMessage
from email.policy import default as email_default_policy
from email.utils import getaddresses

import httpx
import msal

from .config import Config

logger = logging.getLogger(__name__)

GRAPH_BASE = "https://graph.microsoft.com/v1.0"
GRAPH_SCOPE = ["https://graph.microsoft.com/.default"]


class GraphSendError(RuntimeError):
    """Raised when Graph API rejects the token request or the message."""


def _address_list(header_value: str | None) -> list[dict]:
    if not header_value:
        return []
    return [
        {"emailAddress": {"address": address}}
        for _, address in getaddresses([header_value])
        if address
    ]


def build_graph_message(raw_mime: bytes) -> dict:
    """Parse a raw RFC 822 message into Graph's sendMail JSON message schema.

    Graph's raw-MIME message creation endpoint (POST /users/{id}/messages)
    requires Mail.ReadWrite; the sendMail action only requires the narrower
    Mail.Send, which is all this app is granted (least privilege: it can
    send but never read/modify/delete mail in the restricted mailbox). That
    trade-off is why the message has to be parsed here instead of forwarded
    as-is.

    The MIME From header is intentionally ignored: the sender is always
    GRAPH_SENDER_UPN (enforced by the /users/{upn}/sendMail URL itself and
    by the Exchange Application Access Policy), regardless of what the
    submitting app put in the message.
    """
    parsed: EmailMessage = message_from_bytes(raw_mime, policy=email_default_policy)

    body_part = parsed.get_body(preferencelist=("html", "plain"))
    if body_part is not None:
        content = body_part.get_content()
        content_type = "HTML" if body_part.get_content_type() == "text/html" else "Text"
    else:
        content, content_type = "", "Text"

    attachments = []
    for part in parsed.iter_attachments():
        payload = part.get_content()
        if isinstance(payload, str):
            payload = payload.encode("utf-8")
        attachments.append(
            {
                "@odata.type": "#microsoft.graph.fileAttachment",
                "name": part.get_filename() or "attachment",
                "contentBytes": base64.b64encode(payload).decode("ascii"),
            }
        )

    message: dict = {
        "subject": parsed.get("Subject", ""),
        "body": {"contentType": content_type, "content": content},
        "toRecipients": _address_list(parsed.get("To")),
        "ccRecipients": _address_list(parsed.get("Cc")),
        "bccRecipients": _address_list(parsed.get("Bcc")),
    }
    if attachments:
        message["attachments"] = attachments
    return message


class GraphMailClient:
    """Sends already-assembled MIME messages as GRAPH_SENDER_UPN via Graph API.

    Uses the app-only (client credentials) OAuth2 flow -- no user ever signs
    in interactively. The app registration must be scoped with an Exchange
    Online Application Access Policy restricting it to GRAPH_SENDER_UPN only;
    see README. Without that restriction, Mail.Send (application) can send as
    any mailbox in the tenant.
    """

    def __init__(self, config: Config):
        # Note: MSAL validates the authority via a live call to
        # login.microsoftonline.com during construction, so this must run
        # with network access available (fine at process startup, but not
        # inside the asyncio event loop -- see send_mime for the hot path).
        self._sender_upn = config.graph_sender_upn
        self._app = msal.ConfidentialClientApplication(
            client_id=config.graph_client_id,
            client_credential=config.graph_client_secret,
            authority=f"https://login.microsoftonline.com/{config.graph_tenant_id}",
        )

    def _acquire_token(self) -> str:
        # MSAL caches silently and only calls out to AAD when the cached
        # token is missing/expired, but the call itself is a blocking HTTP
        # request -- keep it off the asyncio event loop (see send_mime).
        result = self._app.acquire_token_for_client(scopes=GRAPH_SCOPE)
        if "access_token" not in result:
            raise GraphSendError(
                f"Failed to acquire Graph token: {result.get('error')}: "
                f"{result.get('error_description')}"
            )
        return result["access_token"]

    async def send_mime(self, raw_mime: bytes) -> None:
        token = await asyncio.to_thread(self._acquire_token)
        message = build_graph_message(raw_mime)

        async with httpx.AsyncClient(base_url=GRAPH_BASE, timeout=30.0) as client:
            resp = await client.post(
                f"/users/{self._sender_upn}/sendMail",
                headers={"Authorization": f"Bearer {token}"},
                json={"message": message, "saveToSentItems": False},
            )
            if resp.status_code >= 400:
                raise GraphSendError(
                    f"Graph sendMail failed ({resp.status_code}): {resp.text}"
                )

        logger.info("Relayed message via Graph as %s", self._sender_upn)
