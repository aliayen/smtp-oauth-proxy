# smtp-oauth-proxy

A small prototype: accepts standard, authenticated SMTP connections from
internal apps and relays messages to a Microsoft 365 mailbox via
**Microsoft Graph API** (app-only OAuth2 / client credentials).

M365 doesn't accept Basic Auth for SMTP AUTH (OAuth2/XOAUTH2 only). This
proxy bridges apps that only speak the SMTP protocol with M365's OAuth
requirement.

## Architecture

```
[App] --SMTP AUTH LOGIN/PLAIN + STARTTLS--> [This proxy] --Graph API (OAuth2 client credentials)--> [M365]
```

1. The proxy authenticates incoming SMTP AUTH against a local
   username/password list (these credentials have nothing to do with M365).
2. The accepted message's raw MIME content is parsed with Python's `email`
   module, converted into Graph's `sendMail` JSON schema (`subject`,
   recipients, body, attachments), and sent in a single
   `POST /users/{sender}/sendMail` call.
3. Access to Graph is obtained via the **app-only (client credentials)
   OAuth2** flow (no user context involved).

   **Why we don't forward the raw MIME straight to Graph:** the first
   attempt created a draft from the raw MIME via
   `POST /users/{sender}/messages` and then sent it via `/send` -- less
   code, no MIME parsing at all. But that two-step approach requires the
   `Mail.ReadWrite` permission; this proxy is only granted `Mail.Send`
   (deliberately: the proxy should only be able to send, never read or
   delete existing mail in the restricted mailbox). Since the `sendMail`
   action only requires `Mail.Send`, the raw MIME had to be parsed into
   JSON suitable for `sendMail` instead -- more code in exchange for less
   privilege.

## Security note (important)

Granting this app the `Mail.Send` **Application** permission in Entra ID
lets it send as **any mailbox in the tenant** by default. You must
restrict it to the sender address (`GRAPH_SENDER_UPN`) with
`New-ApplicationAccessPolicy` (Exchange Online PowerShell). Otherwise, if
this proxy is ever compromised, an attacker could send email as any user
in the tenant.

## M365-side setup (admin steps)

These steps happen in the Azure/Entra portal and Exchange Online
PowerShell, done by a tenant admin -- they're not part of the proxy code.

**Note:** this flow never needs the `GRAPH_SENDER_UPN` mailbox's (e.g.
`smtp@crudfab.com`) own password. The proxy sends as that mailbox using
the *app's identity* (client_id + client_secret) via Graph API; the
mailbox's own password is never used anywhere.

1. **Create an app registration in Entra ID** (portal.azure.com →
   Microsoft Entra ID → App registrations → New registration). No
   redirect URI needed (this is a non-interactive/daemon app).
2. From the **Overview** page, copy the `Application (client) ID` and
   `Directory (tenant) ID` → into `.env` as `GRAPH_CLIENT_ID` and
   `GRAPH_TENANT_ID`.
3. **Certificates & secrets** → New client secret → set an expiry →
   **copy the generated value immediately** (it's never shown again) →
   into `.env` as `GRAPH_CLIENT_SECRET`.
4. **API permissions** → Add a permission → Microsoft Graph →
   **Application permissions** → `Mail.Send` → Add.
5. On the same page, click **"Grant admin consent for <tenant>"**
   (requires the Global Administrator or Application Administrator role).
   `Mail.Send` won't work without this.
6. If `smtp@crudfab.com` doesn't already exist as a mailbox, create it in
   the Exchange admin center as a **Shared Mailbox** (no license required).
7. **Restrict it with an Application Access Policy (a required security
   step):** `Mail.Send` (application) grants send access to every mailbox
   in the tenant by default. `scripts/setup-application-access-policy.ps1`
   restricts it to a single mailbox (`smtp@crudfab.com`). The script
   downloads and imports the `ExchangeOnlineManagement` module from an
   ASCII-only, non-OneDrive path
   (`%LOCALAPPDATA%\smtp-oauth-proxy\PSModules`) -- if your default
   PowerShell module path runs through a OneDrive-synced "Documents"
   folder and the company name contains an accented character, MSAL's
   native `msalruntime.dll` fails to load there and
   `Connect-ExchangeOnline` throws "type initializer for
   'Microsoft.Identity.Client.NativeInterop.API' threw an exception" (a
   known MSAL.NET issue). The `Connect-ExchangeOnline` step opens an
   interactive browser sign-in with an Exchange Administrator/Global
   Administrator account:

   ```powershell
   .\scripts\setup-application-access-policy.ps1 `
       -AppId "<Application (client) ID from step 3>" `
       -SenderMailbox "smtp@crudfab.com" `
       -AdminUpn "admin@crudfab.com"
   ```

   If you already hit the error above **in the same PowerShell window**,
   close it and open a new one before running the script -- the broken
   native assembly may already be loaded into that process, and .NET
   assemblies can't be unloaded within a process, so it'll keep failing no
   matter which path you load it from.

   At the end, the script should show both "Granted" for
   `smtp@crudfab.com` and "Denied" for some other random user -- don't
   consider this step done until both are verified. Policy changes can
   take up to ~30 minutes to propagate; if you see "Denied" right away,
   wait a few minutes and retry with `Test-ApplicationAccessPolicy`.

## Setup (prototype / development)

```bash
python -m venv .venv
.venv\Scripts\activate   # Windows
pip install -r requirements.txt
copy .env.example .env   # fill in the values
copy users.example.yaml users.yaml   # define local SMTP users
python -m smtp_oauth_proxy.main
```

If you don't have a real certificate for `SMTP_TLS_CERT_PATH`/`SMTP_TLS_KEY_PATH`,
you can generate a self-signed one for local testing:

```bash
openssl req -x509 -newkey rsa:2048 -keyout certs/server.key -out certs/server.crt -days 365 -nodes -subj "/CN=localhost"
```

## Testing

```bash
pip install -r requirements-dev.txt
pytest
```

Tests cover local SMTP AUTH verification (`tests/test_auth.py`) and the
whole SMTP flow end-to-end over a real STARTTLS connection -- unauthenticated
`MAIL FROM` rejection, wrong-password rejection, and relaying to the Graph
client with correct credentials (`tests/test_server.py`, the Graph API
call is mocked).

## Docker

```bash
docker build -t smtp-oauth-proxy:latest .
```

Built on `python:3.12-alpine`, not `-slim`. Debian-based `-slim` images still
pull in `perl-base` (an "Essential" Debian package, unrelated to anything
this proxy uses) along with the rest of the apt/dpkg package family --
Alpine avoids that whole class of image-scanner findings, and all of this
project's dependencies (including the ones with C extensions: argon2-cffi,
cffi, cryptography, PyYAML) ship prebuilt musllinux wheels, so no compiler
toolchain is needed in the image either. Verified by resolving the full
`requirements.txt` dependency tree against the musllinux platform tag: every
package downloads as a prebuilt wheel, none need to build from source.

The container doesn't expect you to hand-create `users.yaml`: credentials
you provide via the `SMTP_USERS_JSON` environment variable (plaintext
`{"user": "password"}` JSON) are hashed by `docker-entrypoint.sh` into
`SMTP_USERS_FILE` on every startup via `smtp_oauth_proxy.generate_users`
-- the plaintext password never lands on disk.

Quick local test (self-signed certificate + a single user):

Don't pass settings inline with `-e` -- values containing quotes, like
`SMTP_USERS_JSON`'s `{"..."}`, can get mangled during shell/`docker.exe`
command-line re-parsing (particularly on Windows with the PowerShell +
Docker Desktop combination) and blow up inside the container with a
`JSONDecodeError`. Read them from a file with `--env-file` instead -- since
no shell gets in the way, this problem doesn't happen, and the values
don't end up in shell history either:

```bash
copy docker.env.example docker.env   # also works in PowerShell; fill in the values

openssl req -x509 -newkey rsa:2048 -keyout certs\server.key -out certs\server.crt -days 365 -nodes -subj "/CN=localhost"

docker run --rm -p 587:587 --env-file docker.env `
  -v .\certs\server.crt:/etc/smtp-oauth-proxy/tls/tls.crt:ro `
  -v .\certs\server.key:/etc/smtp-oauth-proxy/tls/tls.key:ro `
  smtp-oauth-proxy:latest
```

(The line-continuation backtick `` ` `` above is for PowerShell; use `\`
in bash/zsh.)

If you're running this from Git Bash instead of native PowerShell/cmd,
set `MSYS_NO_PATHCONV=1` before the `docker run` command -- MSYS's
automatic POSIX-to-Windows path conversion mangles single-file bind mounts
like `-v .\certs\server.crt:/etc/smtp-oauth-proxy/tls/tls.crt:ro`, and the
container fails at startup with `FileNotFoundError` because the mount
silently didn't happen.

`docker build --check` runs clean (no warnings). If you see
`SecretsUsedInArgOrEnv` flagging `SMTP_TLS_KEY_PATH`, that's a false
positive from the checker matching on the substring "KEY" in the
variable name -- it's a file path, not a secret value (see the
`# check=skip=...` directive at the top of the Dockerfile).

Built and ran the real image against this Dockerfile: `docker build
--check` reported no warnings, the container starts, `generate_users`
correctly hashes `SMTP_USERS_JSON` into `/app/run/users.yaml`, and a real
SMTP AUTH flow against it behaves identically to the non-container tests
(530 unauthenticated, 535 wrong password, successful login against the
generated users.yaml). Confirmed inside the running container: no `perl`,
no `apt`/`dpkg`, and the process runs as uid 10001 (non-root).

`pip` itself is also removed from the final image (`python -m pip
uninstall -y pip`), along with the separate pip wheel bundled inside the
stdlib's `ensurepip` module -- nothing at runtime here ever invokes pip or
creates a venv, so keeping either around is just unused attack surface (and
a vulnerability scanner will flag whatever pip version the base image
happens to ship, same as it did for Perl). Note that removing files in a
later Docker layer doesn't shrink the image's on-disk layer history -- it
only removes them from the final container's filesystem view, which is
what both a running container and (for tools that scan the merged image
state, e.g. Docker Scout) a vulnerability scanner actually see. Verified
directly: `find /` inside the built container turns up no pip files
(module import, `pip` command, and the `ensurepip` bundled wheel are all
gone) while the app's own modules still import fine.

## Helm

The chart lives under [charts/smtp-oauth-proxy](charts/smtp-oauth-proxy).
Verified with `helm lint` and `helm template` (with both dev and
production value sets); `helm install` against a real cluster couldn't be
tried here (no `kubectl`/cluster access in this sandbox).

**Dev/test setup** (self-signed certificate generated automatically,
users and secret passed directly via `--set`):

```bash
helm install smtp-relay charts/smtp-oauth-proxy \
  --set graph.tenantId=<Directory tenant ID> \
  --set graph.clientId=<Application client ID> \
  --set graph.clientSecret=<client secret> \
  --set graph.senderUpn=smtp@crudfab.com \
  --set-json 'users.inline={"app1":"s3cret-pw"}'
```

**Production setup** (secrets are referenced from pre-existing K8s
Secrets, none of them stay in plaintext in the Helm release values):

```bash
helm install smtp-relay charts/smtp-oauth-proxy \
  --set graph.tenantId=<Directory tenant ID> \
  --set graph.clientId=<Application client ID> \
  --set graph.senderUpn=smtp@crudfab.com \
  --set graph.existingSecretName=<Secret containing GRAPH_CLIENT_SECRET> \
  --set users.existingSecretName=<Secret containing users.json> \
  --set tls.existingSecretName=<kubernetes.io/tls Secret, e.g. from cert-manager> \
  --set image.repository=<registry>/smtp-oauth-proxy --set image.tag=<tag>
```

Every field in `values.yaml` (`graph.*`, `smtp.*`, `tls.*`, `users.*`,
`resources`, `securityContext`, ...) is documented with comments. If
`tls.existingSecretName` isn't set, the chart generates a self-signed
certificate and keeps reusing the same one across `helm upgrade` runs (by
reading the existing Secret in the namespace via `lookup`) -- it won't
generate a new certificate and needlessly restart the pod on every
upgrade.

## Status

This is a **prototype**, not yet production-ready. What's missing / next steps:

- [ ] Certificate-based client auth (instead of a secret)
- [ ] Durable retry/queue (in case a Graph call fails transiently)
- [ ] Configurable logging/observability
- [x] Tests (for auth, the SMTP flow, MIME->Graph parsing, and users.yaml generation)
- [x] End-to-end verification against a real Entra ID app registration --
      plaintext, HTML-body, and attachment messages were actually sent
      and delivered against the crudfab.com tenant
- [x] Trying the Docker image with a real `docker build`/`docker run` --
      built and ran the actual Alpine-based image, verified the full SMTP
      AUTH flow against it, and confirmed no perl/apt/dpkg and non-root
      (uid 10001) inside the running container
- [ ] Trying the Helm chart with `helm install` on a real Kubernetes
      cluster (no cluster access in this sandbox; `helm lint`/`helm
      template` verified the rendered output, but whether the pod
      actually comes up was never tested)
