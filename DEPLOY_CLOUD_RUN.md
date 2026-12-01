# Deploying Ilubot to Google Cloud Run (with Redis)

Ilubot runs on Cloud Run as **one service with two containers**:

| Container | Image | Role |
|---|---|---|
| `ilubot` (ingress, port 8080) | built from this repo by Cloud Build | 3D tutor UI, `/embed.js`, WebSocket calls, webhook API `/api/v1/*` |
| `redis` (sidecar) | `redis:7-alpine` | conversation sessions + history, auto-deleted after 30 min idle |

The containers share `localhost`, so Ilubot reaches Redis at `redis://localhost:6379/0`. Redis is never exposed to the internet.

---

## Deploy

```bash
# Uses GEMINI_API_KEY (and optionally ILUBOT_API_KEYS, WEBHOOK_SECRET, ALLOWED_ORIGINS) from .env
PROJECT=ayabot-492114 REGION=asia-south1 ./deploy/deploy_cloud_run.sh
```

The script ([deploy/deploy_cloud_run.sh](deploy/deploy_cloud_run.sh)):
1. Enables Cloud Run, Cloud Build, Artifact Registry, Secret Manager and IAM APIs.
2. Builds the image in **Cloud Build** (linux/amd64, which matters when deploying from an Apple-silicon Mac) and pushes it to Artifact Registry.
3. Stores `GEMINI_API_KEY`, `ILUBOT_API_KEYS` and `WEBHOOK_SECRET` in **Secret Manager**. API key and webhook secret are generated on the first deploy if `.env` doesn't set them, and kept on later deploys.
4. Creates the `ilubot-run` service account, which can only read those three secrets.
5. Applies [deploy/cloudrun-service.yaml](deploy/cloudrun-service.yaml) and makes the service public.

Re-run the same command to ship a new version. Options (env vars): `SERVICE` (default `ilubot`), `ALLOWED_ORIGINS` (default `*`), `GEMINI_MODEL`, `TEACHING_LANGUAGE`, `PUBLIC=false`.

Get the credentials your sites need:
```bash
gcloud secrets versions access latest --secret ilubot-api-keys       --project ayabot-492114
gcloud secrets versions access latest --secret ilubot-webhook-secret --project ayabot-492114
```

---

## Why one always-on instance

The Redis sidecar keeps sessions in **that instance's memory**:
- **min = max = 1 instance.** More instances would each have their own Redis, so a student could lose their history between requests. Scale-to-zero would also wipe it.
- **CPU always allocated** (`cpu-throttling: false`). Voice calls over WebSocket, callback-mode replies (sent after the `202`) and Redis expiry all need CPU between requests.
- **Session affinity** is on, and the request timeout is 3600s (the longest a single voice call can run).

Sessions survive normal operation, but a **new deploy or instance restart clears them**. That is acceptable for 30-minute tutoring sessions.

One instance handles up to 250 concurrent connections. To scale beyond that, or to make history survive deploys, replace the sidecar with **Memorystore for Redis**: create an instance, give the service Direct VPC egress to its network, set `REDIS_URL=redis://<memorystore-ip>:6379/0`, remove the `redis` container, and raise `maxScale`.

---

## After deploying

- **Embed on any site:** `<script src="https://<service-url>/embed.js" defer></script>`
- **Webhook:** `POST https://<service-url>/api/v1/chat` with `Authorization: Bearer <api key>`. See [INTEGRATION_GUIDE.md](INTEGRATION_GUIDE.md).
- **Restrict sites:** `ALLOWED_ORIGINS=https://school.example,https://lms.example ./deploy/deploy_cloud_run.sh`
- **Custom domain:** Cloud Run → Manage Custom Domains (e.g. `tutor.yourdomain.com`).
- **Logs:** `gcloud run services logs read ilubot --region asia-south1 --project ayabot-492114`

## Local testing

```bash
cp .env.example .env   # fill in GEMINI_API_KEY etc.
docker compose up -d --build
open http://localhost:8080
```
