from __future__ import annotations

from smtp_oauth_proxy.auth import UserStore, hash_password


def test_verify_accepts_correct_password():
    store = UserStore({"app1": hash_password("s3cret-pw")})
    assert store.verify("app1", "s3cret-pw") is True


def test_verify_rejects_wrong_password():
    store = UserStore({"app1": hash_password("s3cret-pw")})
    assert store.verify("app1", "wrong") is False


def test_verify_rejects_unknown_user():
    store = UserStore({"app1": hash_password("s3cret-pw")})
    assert store.verify("nobody", "whatever") is False


def test_load_reads_users_yaml(tmp_path):
    users_file = tmp_path / "users.yaml"
    users_file.write_text(
        f"""
users:
  app1:
    password_hash: "{hash_password('s3cret-pw')}"
""",
        encoding="utf-8",
    )
    store = UserStore.load(users_file)
    assert store.verify("app1", "s3cret-pw") is True


def test_load_raises_when_no_users_defined(tmp_path):
    users_file = tmp_path / "users.yaml"
    users_file.write_text("users: {}\n", encoding="utf-8")
    try:
        UserStore.load(users_file)
    except RuntimeError:
        pass
    else:
        raise AssertionError("expected RuntimeError for empty user list")
