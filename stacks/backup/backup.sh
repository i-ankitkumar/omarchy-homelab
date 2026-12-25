#!/usr/bin/env bash
# Back up the things that cannot be rebuilt from this repo.
#
# Two deliberate choices:
#
# 1. Logical dumps, not Docker volume copies. A live Postgres data directory
#    copied mid-write is not a consistent backup, so a raw volume snapshot is
#    a restore you cannot trust. Reading /var/lib/docker/volumes also needs
#    root, and this runs unprivileged from a systemd --user timer.
#
# 2. restic runs from a container, so no host package install is required.
#    It runs as your own uid/gid, so restored files stay owned by you.
#
# Config is captured including secrets, because a restore without the keys is
# useless. The restic repository is encrypted, so that is safe.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_DIR"

[ -f .env ] || { echo "missing $REPO_DIR/.env (cp .env.example .env)" >&2; exit 1; }
set -a; . ./.env; set +a

: "${RESTIC_REPOSITORY:?set RESTIC_REPOSITORY in .env}"
: "${RESTIC_PASSWORD_FILE:?set RESTIC_PASSWORD_FILE in .env}"
[ -r "$RESTIC_PASSWORD_FILE" ] || {
  echo "cannot read $RESTIC_PASSWORD_FILE" >&2
  echo "create it with: install -m 600 /dev/null $RESTIC_PASSWORD_FILE && openssl rand -base64 32 > $RESTIC_PASSWORD_FILE" >&2
  exit 1
}

RESTIC_IMAGE="${RESTIC_IMAGE:-restic/restic:latest}"
CACHE_DIR="${RESTIC_CACHE_DIR:-$HOME/.cache/restic}"
mkdir -p "$CACHE_DIR"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/homelab-backup.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# Run restic in a container as the invoking user.
# RESTIC_CACHE_DIR is mandatory: as a non-root user the container would
# otherwise try to create /.cache and fail with "permission denied".
restic() {
  docker run --rm --user "$(id -u):$(id -g)" \
    -e HOME=/w -e RESTIC_CACHE_DIR=/w/.cache \
    -e RESTIC_PASSWORD_FILE=/pw \
    -v "$RESTIC_PASSWORD_FILE:/pw:ro" \
    -v "$CACHE_DIR:/w/.cache" \
    -v "$STAGE:/stage:ro" \
    -v "$RESTIC_REPOSITORY:/repo" \
    "$RESTIC_IMAGE" "$@"
}

echo "==> 1/5 repository"
if restic snapshots --repo /repo --json >/dev/null 2>&1; then
  echo "    existing repository at $RESTIC_REPOSITORY"
else
  echo "    initialising repository at $RESTIC_REPOSITORY"
  restic init --repo /repo >/dev/null
fi

echo "==> 2/5 dumping databases"
# Match on the Image column, NOT `docker ps --filter ancestor=postgres`:
# that filter returns nothing when a container was started from a
# digest-pinned reference (postgres:16@sha256:...), which would silently
# produce a backup with no databases in it.
found_db=0
while IFS='|' read -r name _image; do
  [ -n "${name:-}" ] || continue
  found_db=1
  user="$(docker exec "$name" printenv POSTGRES_USER 2>/dev/null || echo postgres)"
  out="$STAGE/${name}.sql"
  if docker exec "$name" pg_dumpall --username="$user" > "$out" 2>"$STAGE/${name}.err"; then
    # A zero-byte dump means the command lied about succeeding.
    if [ ! -s "$out" ]; then
      echo "    $name produced an EMPTY dump, refusing to continue" >&2
      exit 1
    fi
    echo "    $name -> $(basename "$out") ($(du -h "$out" | cut -f1))"
  else
    echo "    $name FAILED: $(tr '\n' ' ' < "$STAGE/${name}.err")" >&2
    exit 1
  fi
done < <(docker ps --format '{{.Names}}|{{.Image}}' | awk -F'|' '$2 ~ /^postgres/')
[ "$found_db" = 1 ] || echo "    (no running Postgres containers found)"

echo "==> 3/5 staging config"
# ~/selfhosted holds the live runtime config that is not all in git.
SELFHOSTED_DIR="${SELFHOSTED_DIR:-$HOME/selfhosted}"
if [ -d "$SELFHOSTED_DIR" ]; then
  tar -C "$(dirname "$SELFHOSTED_DIR")" -czf "$STAGE/selfhosted-config.tar.gz" \
    --exclude="$(basename "$SELFHOSTED_DIR")/backup/repo" \
    --exclude='*/data' --exclude='*/logs' \
    "$(basename "$SELFHOSTED_DIR")" 2>/dev/null || echo "    (could not archive $SELFHOSTED_DIR)"
  echo "    selfhosted-config.tar.gz ($(du -h "$STAGE/selfhosted-config.tar.gz" 2>/dev/null | cut -f1))"
else
  echo "    (no $SELFHOSTED_DIR, skipping)"
fi

# The repo source itself, minus .git and the real .env (secrets are already
# captured in the config archive above where they belong).
tar -C "$REPO_DIR" -czf "$STAGE/repo-source.tar.gz" \
  --exclude='.git' --exclude='./.env' . 2>/dev/null
echo "    repo-source.tar.gz ($(du -h "$STAGE/repo-source.tar.gz" | cut -f1))"

echo "==> 4/5 restic backup"
restic backup /stage --repo /repo \
  --tag homelab --tag "$(hostname -s)" \
  --host "$(hostname -s)" | tail -6

echo "==> 5/5 retention and integrity"
restic forget --repo /repo --tag homelab \
  --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune 2>&1 | tail -3
restic check --repo /repo --read-data-subset=5% 2>&1 | tail -3

echo "==> done"
restic snapshots --repo /repo --tag homelab 2>&1 | tail -6
