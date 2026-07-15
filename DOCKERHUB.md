# smtp-oauth-proxy

A small relay that bridges standard authenticated SMTP (STARTTLS + AUTH
LOGIN/PLAIN) to Microsoft 365. Microsoft 365 no longer accepts SMTP AUTH
with Basic Auth (OAuth2/XOAUTH2 only) -- this image takes on that OAuth
requirement on behalf of apps that can only speak plain SMTP, so they can
keep sending mail through M365.

## How it works

```
[App] --SMTP AUTH + STARTTLS--> [smtp-oauth-proxy] --Graph API (app-only OAuth2)--> [Microsoft 365]
```

1. Incoming SMTP AUTH is checked against a local username/password list
   (unrelated to M365 accounts -- these are credentials specific to this proxy).
2. An accepted message is relayed to Microsoft Graph's `sendMail` action
   using a token obtained via **app-only (client credentials) OAuth2**.
   There is no user context or interactive sign-in involved.
3. The sender identity is always a single, fixed mailbox (`GRAPH_SENDER_UPN`);
   that mailbox's own password is never used anywhere.

## Quick start

The container doesn't expect you to hand-create `users.yaml`: plaintext
credentials you provide via the `SMTP_USERS_JSON` environment variable are
automatically hashed and written to disk on every startup -- the plaintext
password never lands on disk.

Provide values via **`--env-file`, not inline `-e`** -- values containing
quotes (like `SMTP_USERS_JSON`) can get mangled by command-line
re-parsing in some shell/CLI combinations (Windows + PowerShell in
particular).

```
# env.list
GRAPH_TENANT_ID=<Entra ID Directory tenant ID>
GRAPH_CLIENT_ID=<Entra ID Application client ID>
GRAPH_CLIENT_SECRET=<client secret>
GRAPH_SENDER_UPN=smtp@example.com
SMTP_USERS_JSON={"app1":"s3cret-pw"}
```

```bash
docker run --rm -p 587:587 --env-file env.list \
  -v /path/to/tls.crt:/etc/smtp-oauth-proxy/tls/tls.crt:ro \
  -v /path/to/tls.key:/etc/smtp-oauth-proxy/tls/tls.key:ro \
  <namespace>/smtp-oauth-proxy:latest
```

## Environment variables

| Variable | Required | Description |
|---|---|---|
| `GRAPH_TENANT_ID` | Yes | Entra ID Directory (tenant) ID |
| `GRAPH_CLIENT_ID` | Yes | Application (client) ID of the Entra ID app registration |
| `GRAPH_CLIENT_SECRET` | Yes | App registration client secret |
| `GRAPH_SENDER_UPN` | Yes | The **single** M365 mailbox this proxy sends as |
| `SMTP_USERS_JSON` | Yes* | Plaintext `{"user":"password"}` JSON, hashed into `users.yaml` on container startup |
| `SMTP_LISTEN_HOST` | No | Defaults to empty (all interfaces). Do NOT use `0.0.0.0` -- breaks the startup check on some platforms |
| `SMTP_LISTEN_PORT` | No | Defaults to `587` |
| `SMTP_TLS_CERT_PATH` / `SMTP_TLS_KEY_PATH` | No | Default to `/etc/smtp-oauth-proxy/tls/tls.crt` and `tls.key` -- mount a TLS certificate there |
| `SMTP_USERS_FILE` | No | Defaults to `/app/run/users.yaml` (where the generated file is written) |

*If `SMTP_USERS_JSON` isn't set and `SMTP_USERS_FILE` isn't supplied some
other way (e.g. a volume mount), the container has no users to
authenticate against and fails at startup.

## Volumes / Ports

- **587/tcp**: SMTP listener (STARTTLS + AUTH LOGIN/PLAIN)
- `/etc/smtp-oauth-proxy/tls/tls.crt`, `/etc/smtp-oauth-proxy/tls/tls.key`: TLS certificate (mount read-only)
- `/app/run`: where `users.yaml` gets generated; must be writable (owned by the image's non-root `appuser`, uid 10001)

## Security notes

- **An Application Access Policy is required:** granting this app
  `Mail.Send` (Application) in Entra ID lets it send as **any** mailbox in
  the tenant by default. Restrict it to `GRAPH_SENDER_UPN` only via an
  Exchange Online Application Access Policy -- otherwise, if this
  container is ever compromised, an attacker could send mail as anyone in
  the tenant.
- Grant **only `Mail.Send`**, not `Mail.ReadWrite` -- the proxy parses the
  MIME message and sends it through Graph's `sendMail` action, so it never
  needs to read or delete existing mail in the mailbox, and shouldn't be
  granted the permission to.
- Runs as a non-root user (uid 10001); the only writable directory is
  `/app/run`.
- `GRAPH_CLIENT_SECRET` and `SMTP_USERS_JSON` are only ever supplied via
  environment variables/Secrets -- no secret is baked into the image itself.

## Helm

A Helm chart (`charts/smtp-oauth-proxy`) is available in the source repo
for running this on Kubernetes -- every setting, including the TLS
certificate, Graph credentials, and SMTP users, is configurable through
`values.yaml`. Supports both a quick dev setup (self-signed certificate
generated automatically) and a production setup (referencing
pre-existing Kubernetes Secrets).

## Source

See the source repository for the code, tests, and the M365-side setup
steps (Entra ID app registration, Application Access Policy).
