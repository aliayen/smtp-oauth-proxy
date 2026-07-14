FROM python:3.12-slim AS builder
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

FROM python:3.12-slim
WORKDIR /app

RUN groupadd --gid 10001 appuser \
    && useradd --uid 10001 --gid appuser --create-home --shell /usr/sbin/nologin appuser

COPY --from=builder /install /usr/local
COPY smtp_oauth_proxy ./smtp_oauth_proxy
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh \
    && mkdir -p /app/run \
    && chown -R appuser:appuser /app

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
