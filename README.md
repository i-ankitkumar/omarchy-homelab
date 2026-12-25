# omarchy-homelab

A single-node homelab that runs **on the machine you already work on**.

Most homelab guides assume a spare server in a cupboard. This one assumes an
Omarchy (Arch + Hyprland) desktop that is also your daily driver: 4 cores,
16 GB RAM, one btrfs root, and a Tailscale tailnet. That constraint drives
every choice here, including the ones that look like omissions.

The interesting part is not the containers. It is the four problems that
turned out to be non-obvious on a real ufw-protected host, each of which is
documented where it bit:

- **Backups that were never restored.** The box had none at all. `stacks/backup`
  does logical Postgres dumps into an encrypted restic repository, and
  `restore-drill.sh` replays every dump into a throwaway container and diffs it
  against live. A backup you have never restored is a rumour.
- **Monitoring that raised nothing.** Prometheus was collecting happily with
  zero rules loaded. `stacks/alerting` adds rules, Alertmanager, blackbox
  probes, and a webhook relay to Telegram.
- **Probes that silently cannot work.** On a host running ufw, a container
  cannot reach `127.0.0.1` or the tailnet address, and a host-network probe
  cannot be scraped by Prometheus. Both obvious designs produce a stack that
  reports healthy while probing nothing. See
  [docs/alerting.md](docs/alerting.md).
- **A dashboard whose allowlist is decorative.** Homepage ships no Host
  validation in the images tested, so `HOMEPAGE_ALLOWED_HOSTS` does nothing.
  Documented rather than trusted. See [docs/dashboard.md](docs/dashboard.md).

## Layout

```
stacks/
  backup/      restic backups + a restore drill + a systemd --user timer
  alerting/    alert rules, Alertmanager, blackbox probes, Telegram relay
  dashboard/   Homepage, one page linking every service
scripts/
  bootstrap.sh  first-run setup, safe to re-run
  verify.sh     probes the LIVE system; green means services answered
docs/           the reasoning, including what did not work
```

## Quick start

```bash
git clone https://github.com/i-ankitkumar/omarchy-homelab
cd omarchy-homelab
./scripts/bootstrap.sh          # writes .env, generates the restic password
$EDITOR .env                    # set TAILNET_IP, and Telegram if you want alerts

./stacks/backup/install-timer.sh
docker compose -f stacks/alerting/docker-compose.yml  --env-file .env up -d
docker compose -f stacks/dashboard/docker-compose.yml --env-file .env up -d

./scripts/verify.sh             # 20 live checks
```

## What it deliberately does not do

This repo is opinionated about a small machine. Each exclusion was tested, not
assumed:

| Not included | Why |
|---|---|
| Proxmox, TrueNAS | They want to own the machine. This is a daily driver with a desktop on it |
| Kubernetes (k3s) | 4 cores and ~4 GB free with 22 containers already running. Docker is the right size here |
| Traefik | Caddy already does this job, with tailnet binds and Cloudflare DNS-01 |
| Pi-hole | CoreDNS already serves the `.lan` zone. Pi-hole would fight it for port 53 |
| Per-container metrics | cAdvisor on this box exposes **zero** Docker container series. Verified, not guessed |
| A docker socket in the dashboard | It is effectively root on the host, for a page that shows links |
| Widgets needing API keys | A public repo should not carry per-host credentials to render a clock |

The reasoning for each, with the tier list this started from, is in
[docs/tier-list-mapping.md](docs/tier-list-mapping.md).

## Security posture

- Nothing binds `0.0.0.0`. Services bind `127.0.0.1`; Caddy binds the tailnet
  address only. `verify.sh` fails if any stack port becomes LAN-reachable.
- No secret is ever committed. `.env` is gitignored, `.env.example` holds names
  and comments only, and CI runs gitleaks on every push.
- The restic repository is encrypted; the password lives in
  `~/.config/restic/password`, outside the repo.
- The Telegram relay is the only process that talks to the internet, outbound
  only, and it defaults to dry-run until you supply a token.

## Verifying it works

`./scripts/verify.sh` is the honest answer to "is this actually running?".
It does not lint config files. It checks that Prometheus has rules loaded, that
Alertmanager is wired, that the restic repository is reachable, that each
tailnet name returns its own status code through Caddy, and that no stack port
leaked onto the LAN.

The LAN-leak check is tested in both directions: with a deliberate
`0.0.0.0` listener it fails, and with the listener removed it passes. A check
that has never been seen failing is not a check.

## License

MIT. See [LICENSE](LICENSE).
