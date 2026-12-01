#!/usr/bin/env bash
# Deploy Ilubot + Redis sidecar to Cloud Run.
#
#   ./deploy/deploy_cloud_run.sh
#
# Overrides (env vars): PROJECT, REGION (us-central1), SERVICE (ilubot),
# ALLOWED_ORIGINS ("*"), GEMINI_MODEL, TEACHING_LANGUAGE, ILUBOT_VOICE (Zephyr), PUBLIC (true).
# Secrets are read from .env (GEMINI_API_KEY, ILUBOT_API_KEYS, WEBHOOK_SECRET) and
# stored in Secret Manager. ILUBOT_API_KEYS / WEBHOOK_SECRET are generated if empty.
set -euo pipefail
cd "$(dirname "$0")/.."

envval() {  # read KEY from .env without sourcing it
  [ -f .env ] || return 0
  # "|| true": a missing key must not trip set -e / pipefail and silently end the script
  { grep -E "^$1=" .env || true; } | tail -1 | cut -d= -f2- | sed -e 's/^["'\'']//' -e 's/["'\'']$//' -e 's/\r$//'
}
trap 'echo "!! Deploy failed at line $LINENO" >&2' ERR

PROJECT="${PROJECT:-$(gcloud config get-value project 2>/dev/null)}"
REGION="${REGION:-us-central1}"
SERVICE="${SERVICE:-ilubot}"
REPO="${REPO:-ilubot}"
ALLOWED_ORIGINS="${ALLOWED_ORIGINS:-$(envval ALLOWED_ORIGINS)}"; ALLOWED_ORIGINS="${ALLOWED_ORIGINS:-*}"
GEMINI_MODEL="${GEMINI_MODEL:-$(envval GEMINI_MODEL)}"; GEMINI_MODEL="${GEMINI_MODEL:-gemini-3.8-live}"
TEACHING_LANGUAGE="${TEACHING_LANGUAGE:-$(envval TEACHING_LANGUAGE)}"; TEACHING_LANGUAGE="${TEACHING_LANGUAGE:-English}"
ILUBOT_VOICE="${ILUBOT_VOICE:-$(envval ILUBOT_VOICE)}"; ILUBOT_VOICE="${ILUBOT_VOICE:-Zephyr}"
PUBLIC="${PUBLIC:-true}"
SA="ilubot-run@${PROJECT}.iam.gserviceaccount.com"
TAG="$(git rev-parse --short HEAD 2>/dev/null || echo build)-$(date +%Y%m%d-%H%M%S)"
IMAGE="${REGION}-docker.pkg.dev/${PROJECT}/${REPO}/ilubot:${TAG}"

[ -n "$PROJECT" ] || { echo "No GCP project. Set PROJECT=... or run gcloud config set project ..."; exit 1; }
echo "==> Project $PROJECT | region $REGION | service $SERVICE | origins $ALLOWED_ORIGINS | voice $ILUBOT_VOICE"

echo "==> Enabling APIs"
gcloud services enable run.googleapis.com cloudbuild.googleapis.com \
  artifactregistry.googleapis.com secretmanager.googleapis.com iam.googleapis.com --project "$PROJECT"

echo "==> Artifact Registry repo"
gcloud artifacts repositories describe "$REPO" --location "$REGION" --project "$PROJECT" >/dev/null 2>&1 || \
  gcloud artifacts repositories create "$REPO" --repository-format docker --location "$REGION" --project "$PROJECT"

echo "==> Building image in Cloud Build (linux/amd64): $IMAGE"
gcloud builds submit --tag "$IMAGE" --project "$PROJECT" .

echo "==> Secrets"
put_secret() {  # name value — creates the secret, or adds a version only if the value changed
  local name="$1" value="$2"
  if ! gcloud secrets describe "$name" --project "$PROJECT" >/dev/null 2>&1; then
    printf %s "$value" | gcloud secrets create "$name" --data-file=- --replication-policy automatic --project "$PROJECT" >/dev/null
    echo "    created $name"
  elif [ "$(gcloud secrets versions access latest --secret "$name" --project "$PROJECT" 2>/dev/null)" != "$value" ]; then
    printf %s "$value" | gcloud secrets versions add "$name" --data-file=- --project "$PROJECT" >/dev/null
    echo "    updated $name"
  else
    echo "    unchanged $name"
  fi
}
existing() { gcloud secrets versions access latest --secret "$1" --project "$PROJECT" 2>/dev/null || true; }

GEMINI_API_KEY="$(envval GEMINI_API_KEY)"
[ -n "$GEMINI_API_KEY" ] || { echo "GEMINI_API_KEY is empty in .env"; exit 1; }
# Keep previously deployed API keys/secret unless .env sets new ones; generate on first deploy.
API_KEYS="$(envval ILUBOT_API_KEYS)"; API_KEYS="${API_KEYS:-$(existing ilubot-api-keys)}"; API_KEYS="${API_KEYS:-$(openssl rand -hex 32)}"
WH_SECRET="$(envval WEBHOOK_SECRET)"; WH_SECRET="${WH_SECRET:-$(existing ilubot-webhook-secret)}"; WH_SECRET="${WH_SECRET:-$(openssl rand -hex 32)}"
put_secret ilubot-gemini-api-key "$GEMINI_API_KEY"
put_secret ilubot-api-keys "$API_KEYS"
put_secret ilubot-webhook-secret "$WH_SECRET"

echo "==> Runtime service account (secret access only)"
gcloud iam service-accounts describe "$SA" --project "$PROJECT" >/dev/null 2>&1 || \
  gcloud iam service-accounts create ilubot-run --display-name "Ilubot Cloud Run runtime" --project "$PROJECT"
for s in ilubot-gemini-api-key ilubot-api-keys ilubot-webhook-secret; do
  gcloud secrets add-iam-policy-binding "$s" --member "serviceAccount:$SA" \
    --role roles/secretmanager.secretAccessor --project "$PROJECT" >/dev/null
done

echo "==> Deploying Cloud Run service (Ilubot + Redis sidecar)"
RENDERED="$(mktemp -t ilubot-service).yaml"
sed -e "s#__SERVICE__#${SERVICE}#g" -e "s#__REGION__#${REGION}#g" -e "s#__IMAGE__#${IMAGE}#g" \
    -e "s#__ALLOWED_ORIGINS__#${ALLOWED_ORIGINS}#g" -e "s#__MODEL__#${GEMINI_MODEL}#g" \
    -e "s#__LANGUAGE__#${TEACHING_LANGUAGE}#g" -e "s#__VOICE__#${ILUBOT_VOICE}#g" -e "s#__SA__#${SA}#g" \
    deploy/cloudrun-service.yaml > "$RENDERED"
gcloud run services replace "$RENDERED" --region "$REGION" --project "$PROJECT"
rm -f "$RENDERED"

if [ "$PUBLIC" = "true" ]; then
  echo "==> Allowing public access (the site widget and API must be reachable)"
  gcloud run services add-iam-policy-binding "$SERVICE" --region "$REGION" --project "$PROJECT" \
    --member allUsers --role roles/run.invoker >/dev/null || \
    echo "    !! Could not make it public (an org policy may block allUsers). Grant access in the console."
fi

URL="$(gcloud run services describe "$SERVICE" --region "$REGION" --project "$PROJECT" --format 'value(status.url)')"
echo
echo "==> Deployed: $URL"
curl -fsS "$URL/health" && echo || echo "    !! health check failed: $URL/health"
cat <<MSG

Embed on any site:   <script src="$URL/embed.js" defer></script>
Webhook endpoint:    POST $URL/api/v1/chat   (Authorization: Bearer <API key>)
Show the API key:    gcloud secrets versions access latest --secret ilubot-api-keys --project $PROJECT
Show webhook secret: gcloud secrets versions access latest --secret ilubot-webhook-secret --project $PROJECT
MSG
