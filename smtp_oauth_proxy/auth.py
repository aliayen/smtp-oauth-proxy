from __future__ import annotations

from pathlib import Path

import yaml
from argon2 import PasswordHasher
from argon2.exceptions import InvalidHash, VerifyMismatchError

_hasher = PasswordHasher()


class UserStore:
    """Local SMTP AUTH credentials for internal apps.

    Unrelated to M365 accounts -- these are only checked at the SMTP front
    door, before a message is relayed via Graph API under GRAPH_SENDER_UPN.
    """

    def __init__(self, users: dict[str, str]):
        self._users = users  # username -> argon2 hash

    @classmethod
    def load(cls, path: Path) -> "UserStore":
        data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        users = {
            username: entry["password_hash"]
            for username, entry in (data.get("users") or {}).items()
        }
        if not users:
            raise RuntimeError(f"No users defined in {path}")
        return cls(users)

    def verify(self, username: str, password: str) -> bool:
        password_hash = self._users.get(username)
        if password_hash is None:
            # Hash anyway so an unknown username doesn't return faster than a
            # known one with a wrong password (avoids a timing side-channel).
            _hasher.hash(password)
            return False
        try:
            _hasher.verify(password_hash, password)
        except (VerifyMismatchError, InvalidHash):
            return False
        return True


def hash_password(password: str) -> str:
    return _hasher.hash(password)


if __name__ == "__main__":
    import getpass

    pw = getpass.getpass("Password to hash: ")
    print(hash_password(pw))
