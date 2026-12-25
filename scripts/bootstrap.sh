#!/usr/bin/env bash
# First-run setup for a fresh clone. Safe to re-run: it never overwrites an
# existing .env or password, and it never touches a running stack.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

echo "==> 1/5 environment file"
if [ -f .env ]; then
  echo "    .env already exists, leaving it alone"
else
  cp .env.example .env
  echo "    created .env from .env.example"
  if command -v tailscale >/dev/null 2>&1; then
    tsip="$(tailscale ip -4 2>/dev/null | head -1 || true)"
    tshost="$(tailscale status --self --peers=false 2>/dev/null | awk '{print $2}' | head -1 || true)"
    [ -n "$tsip" ] && sed -i "s|^TAILNET_IP=.*|TAILNET_IP=$tsip|" .env && echo "    TAILNET_IP=$tsip"
    [ -n "$tshost" ] && sed -i "s|^TS_HOSTNAME=.*|TS_HOSTNAME=$tshost|" .env && echo "    TS_HOSTNAME=$tshost"
  fi
  echo "    review the rest of .env before starting anything"
fi

echo "==> 2/5 restic password"
PW="${RESTIC_PASSWORD_FILE:-$HOME/.config/restic/password}"
if [ -s "$PW" ]; then
  echo "    $PW already exists"
else
  install -d -m 700 "$(dirname "$PW")"
  openssl rand -base64 32 > "$PW"
  chmod 600 "$PW"
  echo "    generated $PW"
  echo "    BACK THIS UP. Without it the repository cannot be decrypted, ever."
fi

echo "==> 3/5 backup repository"
REPO="${RESTIC_REPOSITORY:-}"
if [ -n "$REPO" ] && [[ "$REPO" != s3:* ]]; then
  install -d -m 700 "$REPO"
  echo "    local repository dir ready at $REPO"
  echo "    note: a local path does not survive this disk dying. See docs/backups.md."
elif [ -n "$REPO" ]; then
  echo "    object-store repository configured: $REPO"
  echo "    export AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY before the first run"
fi

echo "==> 4/5 alerting secrets"
if grep -qE '^TELEGRAM_BOT_TOKEN=.+' .env 2>/dev/null; then
  echo "    Telegram already configured"
else
  echo "    relay will run in DRY_RUN (webhooks logged, nothing sent)"
  echo "    to enable: create a bot with @BotFather, message it once, then read"
  echo "    the chat id from https://api.telegram.org/bot<token>/getUpdates"
  echo "    and set TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID in .env"
fi

echo "==> 5/5 next steps"
cat <<'EOF'
    stacks/backup/install-timer.sh          # nightly backups
    docker compose -f stacks/alerting/docker-compose.yml --env-file .env up -d
    docker compose -f stacks/dashboard/docker-compose.yml --env-file .env up -d
    ./scripts/verify.sh                     # proves it all answers
EOF
echo "==> bootstrap complete"
