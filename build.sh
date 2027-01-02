#!/usr/bin/env bash
# Builds the Flutter web bundle. Cloudflare's build image ships no Flutter or
# Dart toolchain, so we fetch one here. The version is pinned so a deploy never
# silently moves onto a new Flutter release.
set -euo pipefail

# ---------------------------------------------------------------------------
# The server this build talks to. The same rule in every Vistar app:
#   the live branch         LIVE_SERVER
#   any other branch        UAT, so a preview never writes to production
#   API_BASE_URL is set     that address
#   no branch, no address   the build stops here (and the app refuses it too)
# ---------------------------------------------------------------------------
LIVE_BRANCH="main"
LIVE_SERVER="https://api.vistarlogitek.com"
API_PATH="/api/v1/note-for-approval"
BRANCH="${CF_PAGES_BRANCH:-${WORKERS_CI_BRANCH:-}}"
if [ -z "${API_BASE_URL:-}" ]; then
  case "$BRANCH" in
    "$LIVE_BRANCH") API_BASE_URL="${LIVE_SERVER}${API_PATH}" ;;
    "") echo "!! API_BASE_URL is not set, and this is not a Cloudflare build." >&2; exit 1 ;;
    *) API_BASE_URL="https://uat-api.vistarlogitek.com${API_PATH}" ;;
  esac
fi
API_BASE_URL="${API_BASE_URL%/}"
if [[ ! "$API_BASE_URL" =~ ^https://[A-Za-z0-9.-]+${API_PATH}$ ]]; then
  echo "!! API_BASE_URL must be https://<host>${API_PATH}, not ${API_BASE_URL}" >&2
  exit 1
fi
echo ">> Server: ${API_BASE_URL} (branch ${BRANCH:-none})"

FLUTTER_VERSION="3.44.4"
FLUTTER_HOME="${HOME}/flutter"
FLUTTER_URL="https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"

if [ ! -x "${FLUTTER_HOME}/bin/flutter" ]; then
  echo "==> Installing Flutter ${FLUTTER_VERSION}"
  curl -fsSL --retry 3 "${FLUTTER_URL}" -o /tmp/flutter.tar.xz
  tar -xf /tmp/flutter.tar.xz -C "${HOME}"
  rm -f /tmp/flutter.tar.xz
fi

export PATH="${FLUTTER_HOME}/bin:${PATH}"

# The SDK ships as a git checkout. CI extracts it as a different owner than the
# one git expects, which makes git refuse to read the repo and flutter abort.
git config --global --add safe.directory "${FLUTTER_HOME}" || true

flutter --version
flutter pub get

DART_DEFINES=(--dart-define=API_BASE_URL="${API_BASE_URL}")

# Usage analytics (lib/core/telemetry/telemetry.dart). On only when BOTH build
# variables are set - ET_APP_ID (nfa_app) and ET_WRITE_KEY (encrypted) - under
# Settings -> Build -> Variables and secrets. Either missing: no define is
# passed and the app sends nothing, exactly as before. ET_BASE_URL is optional
# (events go to the API host by default). Never echo the key.
if [ -n "${ET_APP_ID:-}" ] && [ -n "${ET_WRITE_KEY:-}" ]; then
  DART_DEFINES+=(--dart-define=ET_APP_ID="${ET_APP_ID}" --dart-define=ET_WRITE_KEY="${ET_WRITE_KEY}")
  if [ -n "${ET_BASE_URL:-}" ]; then
    DART_DEFINES+=(--dart-define=ET_BASE_URL="${ET_BASE_URL}")
  fi
  echo "==> Usage analytics on, as ${ET_APP_ID}"
else
  echo "==> Usage analytics off (ET_APP_ID / ET_WRITE_KEY not set)"
fi

# --pwa-strategy=none   no service worker is generated or registered, so a
#                       deploy can never be masked by an offline cache.
# --no-web-resources-cdn  ship CanvasKit with the app. web/index.html takes
#                       Google's smaller copy where it can be reached, and this
#                       one where it cannot, so the app starts without Google.
flutter build web \
  --release \
  --pwa-strategy=none \
  --no-web-resources-cdn \
  "${DART_DEFINES[@]}"

echo "==> Built build/web"
