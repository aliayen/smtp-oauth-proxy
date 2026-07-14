from __future__ import annotations

import json
import os
import sys
from pathlib import Path

import yaml

from .auth import hash_password


def generate(users_json: str, output_path: Path) -> int:
    """Hash plaintext username->password pairs from JSON into a users.yaml.

    Runs at container startup (see docker-entrypoint.sh) so operators
    configure plaintext credentials via a Kubernetes Secret / env var and
    never have to hand-run `python -m smtp_oauth_proxy.auth` or hand-edit
    users.yaml -- the hashed file is regenerated fresh on every start.
    """
    plaintext_users = json.loads(users_json)
    if not plaintext_users:
        raise RuntimeError("SMTP_USERS_JSON is set but contains no users")

    hashed = {
        username: {"password_hash": hash_password(password)}
        for username, password in plaintext_users.items()
    }

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(
        yaml.safe_dump({"users": hashed}, sort_keys=False),
        encoding="utf-8",
    )
    return len(hashed)


def main() -> None:
    users_json = os.environ.get("SMTP_USERS_JSON")
    output_path = Path(os.environ.get("SMTP_USERS_FILE", "users.yaml"))

    if not users_json:
        print(
            f"SMTP_USERS_JSON not set, leaving {output_path} untouched",
            file=sys.stderr,
        )
        return

    count = generate(users_json, output_path)
    print(f"Wrote {count} user(s) to {output_path}")


if __name__ == "__main__":
    main()
