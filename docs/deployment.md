# Deploying the backend

The backend is one container. On start it applies database migrations, loads reference data, then serves the API with the background worker running inside the same process. It needs three services you host separately: PostgreSQL, Redis, and S3-compatible object storage (MinIO).

These steps use Dokploy. Any platform that builds a Dockerfile and sets environment variables works the same way.

## Application settings

| Setting | Value |
|---|---|
| Provider | GitHub, repository `printer-hub`, branch `main` |
| Build path | `/backend` |
| Build type | Dockerfile |
| Docker file | `./Dockerfile` |
| Container port (Domains tab) | `8000` |
| Health check path | `/api/v1/health/ready` |

With autodeploy on, every push to `main` builds and deploys. Migrations run before the API starts; if one fails the container exits and the previous deployment keeps serving.

## Environment variables

Set these in the Environment tab. Do not paste `backend/.env.example` as it is: its values are for a developer's laptop.

### Required

| Variable | Value |
|---|---|
| `PRINTERHUB_ENVIRONMENT` | `production` |
| `PRINTERHUB_SECRET_KEY` | A random string. Signs login tokens. |
| `PRINTERHUB_CREDENTIALS_ENCRYPTION_KEY` | A Fernet key. Encrypts stored printer credentials. |
| `PRINTERHUB_DATABASE_URL` | `postgresql://USER:PASSWORD@HOST:PORT/DATABASE` |
| `PRINTERHUB_REDIS_URL` | `redis://:PASSWORD@HOST:PORT/0` |
| `PRINTERHUB_S3_ENDPOINT_URL` | The MinIO address, reachable from phones |
| `PRINTERHUB_S3_ACCESS_KEY`, `PRINTERHUB_S3_SECRET_KEY` | A MinIO access key |
| `PRINTERHUB_S3_BUCKET` | An existing bucket |

Generate the two keys on your own machine:

```bash
python3 -c "import secrets; print(secrets.token_urlsafe(48))"
```

```bash
python3 -c "import base64, os; print(base64.urlsafe_b64encode(os.urandom(32)).decode())"
```

Why each of these matters:

- **`PRINTERHUB_ENVIRONMENT=production`** makes the service refuse to start without its own secret keys. With `local`, it signs login tokens with a development key that is published in this repository, so anyone could sign in as any user.
- **Give PrinterHub its own database.** It creates tables named `users`, `sessions`, `jobs`, `documents`, and `alembic_version`. In a database shared with another application these collide.
- **The MinIO address must work from a phone.** Uploads and downloads go from the phone straight to MinIO with signed URLs; the API never carries file bytes. If the backend reaches MinIO at an internal address, set that as `PRINTERHUB_S3_ENDPOINT_URL` and the public one as `PRINTERHUB_S3_PUBLIC_ENDPOINT_URL`.
- **Keep a copy of the encryption key.** Stored printer credentials cannot be read without it.

### Push notifications

Pushes are written to the log until this is set.

| Variable | Value |
|---|---|
| `PRINTERHUB_PUSH_BACKEND` | `fcm` |
| `PRINTERHUB_FCM_SERVICE_ACCOUNT_JSON` | The service-account key, base64-encoded |

1. Firebase console → Project settings → **Service accounts** → **Generate new private key**. This downloads a file named like `printerhub-a2a7a-firebase-adminsdk-xxxxx.json`.
2. Encode it and copy it to the clipboard (macOS):

   ```bash
   base64 -i ~/Downloads/printerhub-a2a7a-firebase-adminsdk-xxxxx.json | tr -d '\n' | pbcopy
   ```

3. Paste the result as the value of `PRINTERHUB_FCM_SERVICE_ACCOUNT_JSON` and redeploy.
4. For iPhones: Project settings → Cloud Messaging → upload the APNs authentication key.

This key is not `google-services.json` or `GoogleService-Info.plist`. Those two configure the mobile apps and go into the app project. The backend rejects them with a message that says so.

### Email

Password reset and email verification send a 6-digit code by email. Until this is set, the emails are written to the log instead, codes included, and no user can reset a password or verify an address.

| Variable | Value |
|---|---|
| `PRINTERHUB_EMAIL_BACKEND` | `smtp` |
| `PRINTERHUB_EMAIL_FROM` | `PrinterHub <no-reply@YOUR-DOMAIN>` |
| `PRINTERHUB_SMTP_HOST` | Your provider's SMTP host |
| `PRINTERHUB_SMTP_PORT` | `587` (default) or `465` |
| `PRINTERHUB_SMTP_USERNAME`, `PRINTERHUB_SMTP_PASSWORD` | Your SMTP credentials |
| `PRINTERHUB_SMTP_SECURITY` | `starttls` for port 587 (default), `ssl` for port 465 |

Any SMTP server works: a provider such as Resend, Mailgun, or Amazon SES, or a mail server you already run. The sender address must be one that server is allowed to send from, or the mail lands in spam.

An account with an unverified address can do everything except see and accept invitations from inside the app. Accepting with an invitation link's token still works.

### Optional

| Variable | Default | Purpose |
|---|---|---|
| `PRINTERHUB_CORS_ORIGINS` | `[]` | JSON list of web origins allowed to call the API. Mobile apps need none. |
| `PRINTERHUB_LOG_LEVEL` | `INFO` | |
| `WEB_CONCURRENCY` | `1` | Number of API processes. |
| `PRINTERHUB_EMBEDDED_WORKER` | `true` | Set `false` only when running the worker as its own container. |
| `PRINTERHUB_MAX_CONVERT_SIZE_BYTES` | `52428800` | Largest Office file accepted for conversion to PDF (50 MB). |
| `PRINTERHUB_CONVERT_TIMEOUT_SECONDS` | `120` | One conversion is stopped after this long. |
| `PRINTERHUB_CONVERT_MEMORY_BYTES` | `3221225472` | Address-space cap on each LibreOffice process (3 GiB, Linux only). A conversion that needs more fails as unreadable. |
| `PRINTERHUB_SOFFICE_PATH` | `soffice` | The LibreOffice command. The image has it on the path. |

### LibreOffice in the image

The image installs LibreOffice (Writer, Calc and Impress, without the interface) and the fonts that keep Word, Excel and PowerPoint layouts: the worker converts Office files to PDF by running it, one conversion at a time. It adds about 650 MB of disk to the image (425 MB before, 1.08 GB after; 97 MB and 271 MB as pulled), and a conversion can use up to the memory cap above.

How much a conversion takes, measured in the image under the cap: a 12 MB PowerPoint of 24 full-page photos peaked at 615 MB resident and worked under a 1 GiB cap; a 100,000-row Excel sheet (7 MB, a 273 MB PDF) peaked at 1.5 GB resident and needed between 2.25 and 2.5 GiB of address space, which is why the cap is 3 GiB. Give the container at least 4 GB of memory: the cap plus room for the API, so a large conversion fails on its own instead of the kernel stopping the whole container. On a smaller machine, lower the cap to about 1 GB under the container's memory; the largest spreadsheets then fail as unreadable.

## The web app

`frontend/` is the landing page and, at `/admin`, the admin console for PrinterHub's own staff. It is a second service: a Node server built by `frontend/Dockerfile`.

- **Build it from the repository root**, with `frontend/Dockerfile` as the Dockerfile. In Dokploy that is build path `.` and Docker file `frontend/Dockerfile`. The admin console is built on the API client in `packages/api-client`, which a build from `frontend/` alone cannot see; it fails with an unresolved import.
- **`PRINTERHUB_CORS_ORIGINS` on the backend must list the web app's origin**, for example `["https://printerhub.kcpele.com"]`. Without it the browser blocks every request the admin console makes, and sign-in says the API did not answer.
- `VITE_API_URL`, a build argument, says where the API is. Left out, a production build uses `https://printerhub-backend.kcpele.com`.
- The admin console lets in only an account promoted with `python -m scripts.promote_superuser`. The API enforces that; the console only says so sooner.

## After the first deploy

Check it is healthy:

```bash
curl https://YOUR-DOMAIN/api/v1/health/ready
```

`{"status":"ok","database":"ok","redis":"ok"}` means the API reaches its database and Redis. Interactive API docs are at `/api/docs`.

Make yourself a platform administrator, who manages feature flags and the capability registry. Register an account through the API or the app, then in the container's terminal:

```bash
python -m scripts.promote_superuser you@example.com
```

Turn on default encryption for the bucket. With the MinIO client:

```bash
mc encrypt set sse-s3 ALIAS/BUCKET
```

## Operating

- **Logs** are JSON, one object per line. Each has a `request_id`, which also appears in every error response and in the `X-Request-ID` response header.
- **The worker** sends push notifications and deletes documents past their retention time. It logs `Starting worker for 3 functions` on start.
- **Client addresses.** The image trusts `X-Forwarded-For` from the platform's proxy, so rate limits and the audit log see real addresses. This assumes the container is reachable only through that proxy. If you publish its port directly, set `FORWARDED_ALLOW_IPS` to your proxy's address.

## Running the worker separately

One container is enough until push volume or document cleanup competes with API traffic. To split it, create a second application from the same repository and build path with this command, and set `PRINTERHUB_EMBEDDED_WORKER=false` on the API:

```bash
arq app.worker.WorkerSettings
```

## What to back up

- **PostgreSQL.** All application state.
- **The MinIO bucket.** Cloud documents.
- **The two secret keys.** Above all the encryption key.

Redis holds the task queue and rate-limit counters. Losing it drops queued push notifications and nothing else.
