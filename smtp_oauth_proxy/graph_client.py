from __future__ import annotations

import asyncio
import logging

import httpx
import msal

from .config import Config

logger = logging.getLogger(__name__)

GRAPH_BASE = "https://graph.microsoft.com/v1.0"
GRAPH_SCOPE = ["https://graph.microsoft.com/.default"]


class GraphSendError(RuntimeError):
    """Raised when Graph API rejects the token request or the message."""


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
        headers = {"Authorization": f"Bearer {token}"}

        async with httpx.AsyncClient(base_url=GRAPH_BASE, timeout=30.0) as client:
            create_resp = await client.post(
                f"/users/{self._sender_upn}/messages",
                headers={**headers, "Content-Type": "text/plain"},
                content=raw_mime,
            )
            if create_resp.status_code >= 400:
                raise GraphSendError(
                    f"Graph create-message failed ({create_resp.status_code}): "
                    f"{create_resp.text}"
                )
            message_id = create_resp.json()["id"]

            send_resp = await client.post(
                f"/users/{self._sender_upn}/messages/{message_id}/send",
                headers=headers,
            )
            if send_resp.status_code >= 400:
                raise GraphSendError(
                    f"Graph send-message failed ({send_resp.status_code}): "
                    f"{send_resp.text}"
                )

        logger.info("Relayed message %s via Graph as %s", message_id, self._sender_upn)
