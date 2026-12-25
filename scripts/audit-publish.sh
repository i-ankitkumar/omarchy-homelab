#!/usr/bin/env bash
# Pre-publish audit: refuse to publish anything that leaks host identity or a
# secret. Run before the first push and after any change.
#
# Deliberately checks the STAGED BLOBS with `git show :file`, not `git grep
# --cached`: putting --cached after the pattern makes git error out and the
# check reports "clean" while leaking. A silent pass is worse than no check.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

fail=0
note() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=$((fail+1)); }
ok()   { printf '  \033[32mPASS\033[0m %s\n' "$1"; }

echo "== staged files =="
mapfile -t FILES < <(git diff --cached --name-only)
[ "${#FILES[@]}" -gt 0 ] || { echo "  nothing staged"; exit 1; }
echo "  ${#FILES[@]} files"

echo "== forbidden patterns in staged blobs =="
# Host identity that must never ship in a public repo.
declare -A PATTERNS=(
  ['real tailnet IP']='100\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}'
  ['absolute home path']='/home/[a-z][a-z0-9_-]*'
  ['ssh key material']='BEGIN (OPENSSH|RSA|EC|DSA) PRIVATE KEY'
  ['aws key id']='AKIA[0-9A-Z]{16}'
  ['cloudflare token']='cfut_[A-Za-z0-9_-]{20,}'
)
for label in "${!PATTERNS[@]}"; do
  pat="${PATTERNS[$label]}"
  hits=""
  for f in "${FILES[@]}"; do
    if grep -qE "$pat" < <(git show ":$f" 2>/dev/null); then
      hits="$hits $f"
    fi
  done
  if [ -n "$hits" ]; then
    note "$label found in:$hits"
    for f in $hits; do
      git show ":$f" 2>/dev/null | grep -nE "$pat" | head -3 | sed 's/^/        /'
    done
  else
    ok "no $label"
  fi
done

# ts.net hostnames are handled separately. A plain regex cannot express
# "any ts.net name except the documented placeholder": grep -E has no
# lookahead, and a pattern using (?!...) silently matches nothing, which
# turns this audit into a rubber stamp. So: find every ts.net name, then
# subtract the exact placeholder.
echo "== ts.net hostnames =="
PLACEHOLDER='your-node.your-tailnet.ts.net'
leaked_ts=""
for f in "${FILES[@]}"; do
  while read -r name; do
    [ -n "$name" ] || continue
    [ "$name" = "$PLACEHOLDER" ] && continue
    leaked_ts="$leaked_ts $f:$name"
  done < <(git show ":$f" 2>/dev/null | grep -ohE '[a-zA-Z0-9-]+\.[a-zA-Z0-9-]+\.ts\.net' | sort -u)
done
if [ -n "$leaked_ts" ]; then
  note "real ts.net hostname(s):$leaked_ts"
else
  ok "no real ts.net hostname (placeholder allowed)"
fi

echo "== secrets must never be staged =="
for f in "${FILES[@]}"; do
  case "$f" in
    *.pem|*.key|*.crt|*.p12|*.env)
      # .env.example is the only env file that may be committed.
      if [ "$f" != ".env.example" ] && [[ "$f" != *.example ]]; then
        note "secret-shaped file staged: $f"
      fi
      ;;
  esac
done
[ "$fail" -eq 0 ] && ok "no secret-shaped files staged"

echo "== gitleaks =="
GL="${GITLEAKS:-$(command -v gitleaks || echo "$HOME/.hermes/cache/scratch/gitleaks")}"
if [ -x "$GL" ]; then
  if grep -q 'no leaks found' < <("$GL" dir . --no-banner --redact 2>&1); then
    ok "gitleaks clean"
  else
    note "gitleaks reported findings"
    "$GL" dir . --no-banner --redact 2>&1 | tail -20 | sed 's/^/        /'
  fi
else
  echo "  SKIP gitleaks not installed"
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "audit passed: safe to publish"
else
  echo "audit FAILED: $fail problem(s). Do not push."
fi
exit $(( fail > 0 ))
