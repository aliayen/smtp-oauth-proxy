from __future__ import annotations

import json

import pytest

from smtp_oauth_proxy.auth import UserStore
from smtp_oauth_proxy.generate_users import generate


def test_generate_writes_hashed_yaml_loadable_by_userstore(tmp_path):
    output_path = tmp_path / "users.yaml"
    users_json = json.dumps({"app1": "s3cret-pw", "app2": "other-pw"})

    count = generate(users_json, output_path)

    assert count == 2
    assert output_path.exists()

    raw = output_path.read_text(encoding="utf-8")
    assert "s3cret-pw" not in raw  # plaintext must never land on disk

    store = UserStore.load(output_path)
    assert store.verify("app1", "s3cret-pw") is True
    assert store.verify("app2", "other-pw") is True
    assert store.verify("app1", "wrong") is False


def test_generate_creates_parent_directories(tmp_path):
    output_path = tmp_path / "nested" / "dir" / "users.yaml"
    generate(json.dumps({"app1": "pw"}), output_path)
    assert output_path.exists()


def test_generate_rejects_empty_user_map(tmp_path):
    output_path = tmp_path / "users.yaml"
    with pytest.raises(RuntimeError):
        generate(json.dumps({}), output_path)
