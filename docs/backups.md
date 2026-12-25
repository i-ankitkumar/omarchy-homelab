# Backups

Before this, the host had no backup of anything: no restic, borg or rclone, no
systemd timer, no cron entry. Two Postgres databases and 13.5 GB of Docker
volumes sat on one disk.

## What is backed up, and how

`stacks/backup/backup.sh` captures:

- **Every running Postgres**, via `pg_dumpall`, one file per container.
- **`~/selfhosted`**, the live runtime config not fully in git.
- **This repo's source**, so a restore can reproduce the compose files that
  produced the data.

Two deliberate choices:

**Logical dumps, not volume copies.** A live Postgres data directory copied
mid-write is not a consistent backup, so a raw volume snapshot is a restore you
cannot trust. `pg_dumpall` gives a consistent snapshot, and it does not need
root to read `/var/lib/docker/volumes`.

**restic runs from a container**, so no host package is required. It runs as
your own uid/gid, so restored files stay owned by you. One non-obvious
requirement: `RESTIC_CACHE_DIR` must be set, because as a non-root user the
container otherwise tries to create `/.cache` and fails with
`mkdir /.cache: permission denied`.

Secrets are captured on purpose, because a restore without the keys is
useless. The repository is encrypted, so that is safe.

## Discovery bug worth knowing

The natural way to find Postgres containers is:

```bash
docker ps --filter 'ancestor=postgres'      # returns NOTHING here
```

It finds nothing when a container was started from a digest-pinned reference
such as `postgres:16@sha256:...`. The backup would have succeeded and
contained no databases. The script matches on the `Image` column instead, and
additionally refuses to continue if a dump comes back zero bytes.

## The restore drill

`stacks/backup/restore-drill.sh` proves the backup works:

```
==> 1/5 repository readable          snapshots tagged homelab
==> 2/5 restore latest snapshot      126 MB recovered
==> 3/5 archives intact              tarballs verified
==> 4/5 replay every Postgres dump   into a throwaway container
==> 5/5 compare against live         MATCH
```

It restores into a scratch directory, replays **every** dump into a throwaway
`postgres:16`, and compares each against the live container **of the same
name**. Two defects were found and fixed while writing it:

- It initially compared "the first Postgres container found", which was the
  drill container itself. That reported a `MATCH` against its own restore, a
  false pass.
- It initially drilled only the first dump, skipping the 126 MB one.

Both are now fixed, and the drill fails loudly if a restore produces nothing.

## Scheduling

```bash
./stacks/backup/install-timer.sh
```

Installs a systemd **--user** timer (no root) for 03:17 daily with
`Persistent=true`, so a machine that was asleep at 03:17 runs the backup on
next boot instead of skipping it. `ExecStartPre=/usr/bin/docker info` makes a
dead Docker daemon fail the run rather than silently back up nothing.

## Where the repository should live

Out of the box `RESTIC_REPOSITORY` is a local path. That protects against
deletion, corruption and a bad upgrade. It does **not** protect against this
disk dying, because the backup is on the same disk.

For a real backup, point it at an object store:

```bash
RESTIC_REPOSITORY=s3:https://<accountid>.r2.cloudflarestorage.com/homelab
AWS_ACCESS_KEY_ID=...
AWS_SECRET_ACCESS_KEY=...
```

Cloudflare R2 has no egress fees and a free tier that comfortably covers a
homelab of this size. A second local disk is the other option; on this host
there is an unmounted 931 GB NTFS volume that could serve, but it has not been
touched because reformatting it is destructive and its contents are unknown.

## Retention

`--keep-daily 7 --keep-weekly 4 --keep-monthly 6`, then `--prune`, then
`restic check --read-data-subset=5%`. A repository that is never checked
rots quietly.

## Password

```bash
install -m 600 /dev/null ~/.config/restic/password
openssl rand -base64 32 > ~/.config/restic/password
```

Back this up somewhere outside the machine. Without it the repository cannot
be decrypted, by anyone, ever.
