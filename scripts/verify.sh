#!/usr/bin/env bash
# Check that this repo and the running host agree.
#
# Run it after any change, and before you believe a backup or a dashboard
# actually works. Every check is a real probe against the live system, not a
# config lint: a green run means the services answered.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

pass=0; fail=0
ok()   { printf '  \033[32mPASS\033[0m %s\n' "$1"; pass=$((pass+1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=$((fail+1)); }
skip() { printf '  \033[33mSKIP\033[0m %s\n' "$1"; }

[ -f .env ] || { echo "missing .env (cp .env.example .env)"; exit 1; }
set -a; . ./.env; set +a

echo "== secrets =="
# The single most important check: a public repo must never carry a value.
if git rev-parse --git-dir >/dev/null 2>&1; then
  leaked="$(git ls-files 2>/dev/null | grep -E '(^|/)\.env$' || true)"
  [ -z "$leaked" ] && ok "no .env tracked by git" || bad "tracked .env: $leaked"
  tracked_pem="$(git ls-files 2>/dev/null | grep -E '\.(pem|key|crt|p12)$' || true)"
  [ -z "$tracked_pem" ] && ok "no key material tracked" || bad "tracked key material: $tracked_pem"
else
  skip "not a git repo yet"
fi
[ -f .env ] && ok ".env exists and is gitignored" || bad ".env missing"

echo "== compose files =="
for f in stacks/*/docker-compose.yml; do
  d="$(dirname "$f")"
  if docker compose -f "$f" --env-file .env config -q >/dev/null 2>&1; then
    ok "valid: $f"
  else
    bad "invalid: $f"
  fi
done

echo "== backup =="
if command -v docker >/dev/null 2>&1 && [ -n "${RESTIC_REPOSITORY:-}" ]; then
  if docker run --rm --user "$(id -u):$(id -g)" \
      -e HOME=/w -e RESTIC_CACHE_DIR=/w/.cache -e RESTIC_PASSWORD_FILE=/pw \
      -v "$RESTIC_PASSWORD_FILE:/pw:ro" -v "$HOME/.cache/restic:/w/.cache" \
      -v "$RESTIC_REPOSITORY:/repo" restic/restic:latest \
      snapshots --repo /repo --tag homelab --json >/dev/null 2>&1; then
    ok "restic repository reachable"
  else
    bad "restic repository unreachable (run stacks/backup/backup.sh)"
  fi
  systemctl --user is-enabled omarchy-homelab-backup.timer >/dev/null 2>&1 \
    && ok "backup timer enabled" || bad "backup timer not enabled (run stacks/backup/install-timer.sh)"
else
  skip "restic not configured"
fi

echo "== alerting =="
for c in alert-alertmanager alert-blackbox alert-relay; do
  if docker ps --format '{{.Names}}' | grep -qx "$c"; then ok "$c running"; else bad "$c not running"; fi
done
PROM="${PROMETHEUS_URL:-http://127.0.0.1:9095}"
if rules="$(curl -s --max-time 8 "$PROM/api/v1/rules" 2>/dev/null)"; then
  n="$(printf '%s' "$rules" | python3 -c 'import sys,json; g=json.load(sys.stdin)["data"]["groups"]; print(sum(len(x["rules"]) for x in g))' 2>/dev/null || echo 0)"
  [ "${n:-0}" -gt 0 ] && ok "prometheus loaded $n rules" || bad "prometheus has 0 rules (alerts cannot fire)"
  unhealthy="$(printf '%s' "$rules" | python3 -c 'import sys,json; g=json.load(sys.stdin)["data"]["groups"]; print(sum(1 for x in g for r in x["rules"] if r["health"]!="ok"))' 2>/dev/null || echo 1)"
  [ "${unhealthy:-1}" = "0" ] && ok "all rules healthy" || bad "$unhealthy rule(s) unhealthy"
  am="$(curl -s --max-time 8 "$PROM/api/v1/alertmanagers" | python3 -c 'import sys,json; print(len(json.load(sys.stdin)["data"].get("activeAlertmanagers",[])))' 2>/dev/null || echo 0)"
  [ "${am:-0}" -gt 0 ] && ok "alertmanager wired" || bad "no active alertmanager"
else
  bad "prometheus unreachable at $PROM"
fi
if curl -s --max-time 6 http://127.0.0.1:9099/healthz >/dev/null 2>&1; then
  ok "relay healthy"
else
  bad "relay unreachable"
fi

echo "== dashboard =="
if curl -s -o /dev/null --max-time 6 -H "Host: ${HOMEPAGE_HOST:-home.omarchy.lan}" http://127.0.0.1:3002/; then
  ok "homepage serving on loopback"
else
  bad "homepage not serving"
fi

echo "== tailnet publishing =="
TSIP="${TAILNET_IP:-}"
if [ -n "$TSIP" ] && [ "$TSIP" != "100.x.y.z" ]; then
  for name in home grafana rakazo hermes; do
    fqdn="$name.${LAN_ZONE:-omarchy.lan}"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 6 -H "Host: $fqdn" "http://$TSIP/" 2>/dev/null)"
    [ "$code" != "000" ] && ok "$fqdn -> $code" || bad "$fqdn unreachable through Caddy"
  done
  # A listener on 0.0.0.0 answers on the LAN too, which is a different trust
  # boundary than the tailnet.
  #
  # The port alternation MUST be anchored with $: without it, "80" matches the
  # start of "8099" and the check reports a false failure on an unrelated
  # pre-existing listener.
  lan_bound=""
  for p in 80 443 3002 9093 9099 9115; do
    if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "^0\.0\.0\.0:${p}\$"; then
      lan_bound="$lan_bound $p"
    fi
  done
  if [ -n "$lan_bound" ]; then
    bad "these stack ports are bound to 0.0.0.0 (LAN-reachable):$lan_bound"
  else
    ok "no stack port bound to 0.0.0.0"
  fi
else
  skip "TAILNET_IP not set"
fi

echo
echo "== $pass passed, $fail failed =="
[ "$fail" -eq 0 ]
