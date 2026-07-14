from __future__ import annotations

import logging
import signal
import threading

from .auth import UserStore
from .config import load_config
from .graph_client import GraphMailClient
from .server import build_controller

logging.basicConfig(
    level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s"
)
logger = logging.getLogger(__name__)


def main() -> None:
    config = load_config()
    user_store = UserStore.load(config.smtp_users_file)
    graph_client = GraphMailClient(config)

    # Controller (aiosmtpd) runs its own background thread with its own
    # event loop; start() blocks only until the listening socket is ready.
    controller = build_controller(
        host=config.smtp_listen_host,
        port=config.smtp_listen_port,
        tls_cert_path=config.smtp_tls_cert_path,
        tls_key_path=config.smtp_tls_key_path,
        user_store=user_store,
        graph_client=graph_client,
    )
    controller.start()
    logger.info(
        "smtp-oauth-proxy listening on %s:%s, relaying as %s",
        config.smtp_listen_host,
        config.smtp_listen_port,
        config.graph_sender_upn,
    )

    stop_event = threading.Event()
    signal.signal(signal.SIGINT, lambda *_: stop_event.set())
    signal.signal(signal.SIGTERM, lambda *_: stop_event.set())

    try:
        stop_event.wait()
    finally:
        logger.info("Shutting down")
        controller.stop()


if __name__ == "__main__":
    main()
