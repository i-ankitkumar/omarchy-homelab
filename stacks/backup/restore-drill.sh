#!/usr/bin/env bash
# Prove the backup is restorable.
#
# A backup that has never been restored is a rumour. This restores the latest
# snapshot into a scratch directory, loads the Postgres dump into a throwaway
# container, and compares it against the live database. It never writes to the
# live stack, and it cleans up after itself.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_DIR"
[ -f .env ] || { echo "missing .env (cp .env.example .env)" >&2; exit 1; }
set -a; . ./.env; set +a

: "${RESTIC_REPOSITORY:?set RESTIC_REPOSITORY in .env}"
: "${RESTIC_PASSWORD_FILE:?set RESTIC_PASSWORD_FILE in .env}"

RESTIC_IMAGE="${RESTIC_IMAGE:-restic/restic:latest}"
CACHE_DIR="${RESTIC_CACHE_DIR:-$HOME/.cache/restic}"
mkdir -p "$CACHE_DIR"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/restore-drill.XXXXXX")"
DRILL_PG="restore-drill-pg-$$"
cleanup() {
  docker rm -f "$DRILL_PG" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

restic() {
  docker run --rm --user "$(id -u):$(id -g)" \
    -e HOME=/w -e RESTIC_CACHE_DIR=/w/.cache \
    -e RESTIC_PASSWORD_FILE=/pw \
    -v "$RESTIC_PASSWORD_FILE:/pw:ro" \
    -v "$CACHE_DIR:/w/.cache" \
    -v "$WORK:/w" \
    -v "$RESTIC_REPOSITORY:/repo" \
    "$RESTIC_IMAGE" "$@"
}

echo "==> 1/5 repository readable"
count="$(restic snapshots --repo /repo --tag homelab --json 2>/dev/null \
  | python3 -c 'import sys,json; print(len(json.load(sys.stdin)))' || echo 0)"
[ "${count:-0}" -gt 0 ] || { echo "    no snapshots tagged homelab" >&2; exit 1; }
echo "    $count snapshot(s) tagged homelab"

echo "==> 2/5 restore latest snapshot"
restic restore latest --repo /repo --tag homelab --target /w/restored 2>&1 | tail -2
# backup.sh mounts the staging dir at /stage inside the container, so restic
# records the path as /stage and the restore lands under restored/stage.
SNAP_DIR="$WORK/restored/stage"
if [ ! -d "$SNAP_DIR" ]; then
  # Fall back to searching, so a change to the mount point does not break the
  # drill silently.
  SNAP_DIR="$(find "$WORK/restored" -maxdepth 4 -type d 2>/dev/null \
    | while read -r d; do ls "$d"/*.sql "$d"/*.tar.gz >/dev/null 2>&1 && { echo "$d"; break; }; done)"
fi
[ -n "${SNAP_DIR:-}" ] && [ -d "$SNAP_DIR" ] || {
  echo "    could not locate the staged dir in the restore" >&2
  find "$WORK/restored" -maxdepth 4 2>/dev/null | sed 's/^/      /' >&2
  exit 1
}
echo "    staged dir: $SNAP_DIR"

echo "==> 3/5 archives intact"
shopt -s nullglob
for t in "$SNAP_DIR"/*.tar.gz; do
  if tar -tzf "$t" >/dev/null 2>&1; then
    echo "    OK $(basename "$t") ($(du -h "$t" | cut -f1))"
  else
    echo "    CORRUPT $(basename "$t")" >&2
    exit 1
  fi
done
shopt -u nullglob

echo "==> 4/5 replay every Postgres dump into a throwaway container"
shopt -s nullglob
DUMPS=("$SNAP_DIR"/*.sql)
shopt -u nullglob

if [ "${#DUMPS[@]}" -eq 0 ]; then
  echo "    no .sql dump in the snapshot, skipping the database drill"
else
  failures=0
  for DUMP in "${DUMPS[@]}"; do
    # The dump is named after the container it came from, which is how we
    # pair the restored copy with the live instance. Comparing against "the
    # first postgres container found" would compare the drill container with
    # itself and report a false MATCH.
    src_name="$(basename "$DUMP" .sql)"
    echo "    --- $src_name ($(du -h "$DUMP" | cut -f1))"

    docker rm -f "$DRILL_PG" >/dev/null 2>&1 || true
    docker run -d --name "$DRILL_PG" -e POSTGRES_PASSWORD=drill postgres:16 >/dev/null
    ready=0
    for _ in $(seq 1 45); do
      if docker exec "$DRILL_PG" pg_isready -U postgres >/dev/null 2>&1; then ready=1; break; fi
      sleep 1
    done
    [ "$ready" = 1 ] || { echo "        throwaway Postgres never became ready" >&2; failures=$((failures+1)); continue; }

    # pg_dumpall output carries CREATE DATABASE and role statements, so it
    # replays into a fresh instance. ON_ERROR_STOP=0 because a dump taken
    # from a live instance legitimately contains "role already exists" noise.
    if docker exec -i "$DRILL_PG" psql -U postgres -q -v ON_ERROR_STOP=0 -f - < "$DUMP" >/dev/null 2>&1; then
      echo "        replayed"
    else
      echo "        replay reported errors, checking what actually landed"
    fi

    drill_n="$(docker exec "$DRILL_PG" psql -U postgres -Atc \
      "select count(*) from pg_database where datistemplate=false" 2>/dev/null || echo 0)"
    echo "        restored databases: $drill_n"
    [ "${drill_n:-0}" -gt 0 ] || { echo "        RESTORE PRODUCED NOTHING" >&2; failures=$((failures+1)); continue; }

    # Compare against the live container of the same name, never the drill.
    if grep -qx "$src_name" < <(docker ps --format '{{.Names}}'); then
      lu="$(docker exec "$src_name" printenv POSTGRES_USER 2>/dev/null || echo postgres)"
      live_n="$(docker exec "$src_name" psql -U "$lu" -Atc \
        "select count(*) from pg_database where datistemplate=false" 2>/dev/null || echo '?')"
      echo "        live databases: $live_n"
      if [ "$live_n" = "$drill_n" ]; then
        echo "        MATCH"
      else
        echo "        MISMATCH: live changed since the snapshot, or the dump is incomplete"
        failures=$((failures+1))
      fi
    else
      echo "        (no live container named $src_name, restored copy is the only check)"
    fi
  done

  echo "==> 5/5 result"
  if [ "$failures" -eq 0 ]; then
    echo "    all ${#DUMPS[@]} dump(s) restored and verified"
  else
    echo "    $failures of ${#DUMPS[@]} dump(s) FAILED verification" >&2
    exit 1
  fi
fi

echo "==> restore drill complete"
