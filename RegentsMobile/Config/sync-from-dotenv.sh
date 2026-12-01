#!/usr/bin/env bash
set -euo pipefail

# Copies only the 4 public mobile client settings from the repo's local .env
# into gitignored RegentsMobile/Config/RegentsMobile.local.xcconfig.
# Never copies backend secrets.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENV_FILE="$REPO_ROOT/.env"
OUT_FILE="$SCRIPT_DIR/RegentsMobile.local.xcconfig"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "No .env found at $ENV_FILE" >&2
  exit 1
fi

read_key() {
  local key="$1"
  local raw
  raw="$(grep -E "^${key}=" "$ENV_FILE" | tail -n 1 | cut -d '=' -f 2- || true)"
  # Strip optional surrounding single/double quotes and trailing CR
  raw="${raw%$'\r'}"
  raw="${raw#\"}"
  raw="${raw%\"}"
  raw="${raw#\'}"
  raw="${raw%\'}"
  printf '%s' "$raw"
}

API_URL="$(read_key EXPO_PUBLIC_BASE_URL)"
if [[ -z "$API_URL" ]]; then
  API_URL="$(read_key REGENTS_API_BASE_URL)"
fi
PRIVY_APP_ID="$(read_key EXPO_PUBLIC_PRIVY_APP_ID)"
if [[ -z "$PRIVY_APP_ID" ]]; then
  PRIVY_APP_ID="$(read_key REGENTS_PRIVY_APP_ID)"
fi
PRIVY_CLIENT_ID="$(read_key EXPO_PUBLIC_PRIVY_CLIENT_ID)"
if [[ -z "$PRIVY_CLIENT_ID" ]]; then
  PRIVY_CLIENT_ID="$(read_key REGENTS_PRIVY_CLIENT_ID)"
fi
CDP_PROJECT_ID="$(read_key EXPO_PUBLIC_CDP_PROJECT_ID)"
if [[ -z "$CDP_PROJECT_ID" ]]; then
  CDP_PROJECT_ID="$(read_key REGENTS_CDP_PROJECT_ID)"
fi

# Escape "://" to ":/$()/" so Xcode xcconfig parser does not treat "//" as a comment
API_URL_XCCONFIG="${API_URL/:\/\//:/\$()/}"

cat > "$OUT_FILE" <<EOF
// Auto-generated locally from .env (gitignored — public mobile client IDs only)
REGENTS_API_BASE_URL = ${API_URL_XCCONFIG}
REGENTS_PRIVY_APP_ID = ${PRIVY_APP_ID}
REGENTS_PRIVY_CLIENT_ID = ${PRIVY_CLIENT_ID}
REGENTS_CDP_PROJECT_ID = ${CDP_PROJECT_ID}
EOF

echo "Wrote $OUT_FILE (4 public client settings copied; no secrets)."
