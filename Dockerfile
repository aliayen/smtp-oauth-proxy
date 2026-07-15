# syntax=docker/dockerfile:1
# check=skip=SecretsUsedInArgOrEnv
# The check above flags ENV keys containing "KEY"/"SECRET"/etc. by name
# alone. SMTP_TLS_KEY_PATH is a *path* to a file mounted at runtime (see
# the TLS volume mount in the Helm chart / docker run -v), never a secret
# value -- nothing sensitive is baked into this image via ENV or ARG.
FROM python:3.12-alpine AS builder
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

FROM python:3.12-alpine
WORKDIR /app

RUN addgroup -g 10001 -S appuser \
    && adduser -u 10001 -S -G appuser -H -h /app -s /sbin/nologin appuser

COPY --from=builder /install /usr/local
COPY smtp_oauth_proxy ./smtp_oauth_proxy
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh \
    && mkdir -p /app/run \
    && chown -R appuser:appuser /app \
    && python -m pip uninstall -y pip \
    && rm -rf /usr/local/lib/python3.12/ensurepip
# pip only exists in the final image because the base python:3.12-alpine
# image ships it pre-installed; nothing at runtime here ever calls it
# (dependencies are installed in the builder stage above). Removing it
# drops whatever pip CVEs a scanner would otherwise flag against a tool
# this image never uses after build time. ensurepip bundles its own
# separate copy of the pip wheel (used to bootstrap pip into a fresh venv)
# -- a scanner that inspects .whl contents rather than installed packages
# would still find and flag that copy, so it's removed too; nothing here
# ever creates a venv at runtime either.

# Defaults match what the Helm chart wires up (TLS secret mounted at
# /etc/smtp-oauth-proxy/tls, users.yaml generated into /app/run). Override
# GRAPH_* and SMTP_LISTEN_PORT as needed; leave SMTP_LISTEN_HOST empty to
# bind all interfaces (see README for why "0.0.0.0" is avoided).
ENV PYTHONUNBUFFERED=1 \
    SMTP_USERS_FILE=/app/run/users.yaml \
    SMTP_TLS_CERT_PATH=/etc/smtp-oauth-proxy/tls/tls.crt \
    SMTP_TLS_KEY_PATH=/etc/smtp-oauth-proxy/tls/tls.key \
    SMTP_LISTEN_HOST="" \
    SMTP_LISTEN_PORT=587

USER appuser
EXPOSE 587

ENTRYPOINT ["docker-entrypoint.sh"]
