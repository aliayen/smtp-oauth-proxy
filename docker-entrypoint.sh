#!/bin/sh
set -eu

# Hashes SMTP_USERS_JSON (plaintext, from a mounted Secret) into
# SMTP_USERS_FILE fresh on every start -- see smtp_oauth_proxy/generate_users.py.
# If SMTP_USERS_JSON isn't set, this is a no-op and main.py will fail loudly
# if SMTP_USERS_FILE doesn't already exist from some other source.
python -m smtp_oauth_proxy.generate_users

# exec replaces this shell (PID 1) with the python process so it receives
# SIGTERM directly on pod termination instead of the shell swallowing it.
exec python -m smtp_oauth_proxy.main
