# The homelab tier list, mapped onto one Omarchy box

This started from a published [homelab tier list](https://kestra.io/blogs/homelab-tier-list)
ranking 21 self-hosted apps from S to D. It is a good list. It also assumes a
bare-metal server you can wipe, which is the opposite of a daily-driver
desktop. This page records what each tier meant here, measured rather than
assumed.

Checked on 2026-12-25 against the live host.

## S tier: the essentials

| App | Verdict here |
|---|---|
| Docker | **Already running.** Engine 29.10.1, Compose 5.8.1, 22 containers |
| Proxmox | **Excluded.** It is a hypervisor that wants bare metal. Installing it means wiping the desktop you work on |
| TrueNAS | **Excluded.** No ZFS, and no disk to hand it. The role is filled by a btrfs pool plus restic |

The list's S tier is really "the machine itself". On a single desktop that
tier is already decided before you start.

## A tier

| App | Verdict here |
|---|---|
| Tailscale | **Already running.** This is the transport for everything else |
| Prometheus | **Already running**, but with zero rules. The gap was alerting, not metrics |
| Traefik | **Excluded.** Caddy already reverse-proxies every name, with tailnet binds and Cloudflare DNS-01 for public names |
| Pi-hole | **Excluded.** CoreDNS already serves `omarchy.lan` authoritatively. Pi-hole wants the same port 53 |
| k3s | **Excluded.** 4 cores, ~4.3 GB available, 22 containers. The list itself says stay on Docker at this size |
| Proxmox Backup Server | **Excluded**, but the need is real and was unmet. Answered with restic in `stacks/backup` |
| Kestra | **Excluded.** A JVM orchestrator to restart containers is heavy when a systemd timer and a cron-like scheduler exist. Worth noting the list is published by Kestra |

## B tier

| App | Verdict here |
|---|---|
| Grafana | **Already running**, published as `grafana.omarchy.lan` |
| Forgejo | **Excluded.** A self-hosted Git host plus GitHub is a third one |

## C tier

| App | Verdict here |
|---|---|
| Loki | **Already running** |
| Uptime Kuma | **Not added.** Blackbox probes inside the existing Prometheus give the same signal with one alert path and one notification channel, instead of a second dashboard and a second notifier |
| Vaultwarden | **Deferred.** A password manager is a security decision, not a compose file. It belongs on a box that is not also a browser-and-IDE machine |

## D tier

| App | Verdict here |
|---|---|
| Homepage | **Added.** Cheap, and there are now enough names to justify a front page |
| Portainer | **Excluded.** The Docker CLI is the interface here |
| Home Assistant | **Excluded.** It runs a home, not a lab, and nothing here depends on it |
| Immich | **Deferred.** It wants real storage and RAM this box does not have spare |

## What the list did not cover, and what mattered more

The list ranks apps. The actual gaps on this host were not apps:

1. **No backups of any kind.** No restic, borg or rclone; no timer, no cron
   entry. 13.5 GB of Docker volumes holding two Postgres databases on a single
   disk. The list rates backups as "the insurance of the homelab" and then
   only offers a Proxmox-specific answer.
2. **Prometheus with no rules.** `/api/v1/rules` returned `{"groups":[]}`. The
   list's line that "Prometheus still raises every alert" without Grafana was
   false here: it raised none.
3. **Nothing under version control.** The live config directory had no git
   repository and no `.gitignore`, while holding a `.env` with a real Postgres
   password, an auth secret, an encryption key and two API tokens, plus two
   `.env.bak` files carrying the same 79 keys. A naive `git init && git add .`
   would have published all of it.
4. **Five services open to the LAN on `0.0.0.0`**, including an object-store
   API and a `python3 -m http.server` serving a home directory. The tailnet
   design says bind the tailnet address; these predated it.

Fixing those four was worth more than installing any app on the list.
