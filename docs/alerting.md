# Alerting

Prometheus on this box was collecting metrics and raising nothing: no
`rule_files`, no `alerting` section, and `/api/v1/rules` returned
`{"groups":[]}`. This stack adds the missing half.

## Components

| Service | Role |
|---|---|
| `alert-alertmanager` | Groups, dedupes and routes alerts |
| `alert-blackbox` | Probes service health endpoints over HTTP |
| `alert-relay` | Turns Alertmanager webhooks into Telegram messages |
| Prometheus rules | 11 rules across host, scrape targets and probes |

Rules live in `stacks/alerting/prometheus/rules.yml` and are mounted into the
existing Prometheus container, so there is one source of truth.

## The probe networking problem

This is the part that is easy to get wrong, and it fails silently.

The obvious design is to run blackbox on the host network so it can reach
`127.0.0.1` services and the tailnet address. That does not work, because
Prometheus runs in a container and ufw blocks container-to-host traffic. A
host-network probe cannot be scraped, so the stack looks healthy while
collecting nothing.

The other obvious design is a bridge network with ports published to the host.
That also fails: a bridge container cannot reach `127.0.0.1` services, and it
cannot reach the tailnet address either.

Both were tested on this host and both returned `000`.

What works is joining the **same Docker network as the services** and probing
them by container name:

```yaml
networks:
  observability_obs:
    external: true
```

Verified reachability from inside that network:

```
obs-grafana:3000/api/health      200
obs-prometheus:9090/-/healthy    200
obs-loki:3100/ready              200
obs-tempo:3200/ready             200
obs-alloy:12345/-/healthy        200
obs-node-exporter:9100/metrics   200
obs-cadvisor:8080/healthz        200
```

Note the `expose: ["9115"]` on blackbox rather than `ports:`. Prometheus
reaches it by container name, so it never needs a host port and never becomes
LAN-reachable.

## Why there are no per-container alerts

cAdvisor runs on this box, and its metrics contain **zero** Docker container
series. All 109 `container_memory_usage_bytes` series are host systemd units
(`/system.slice/...`, `/user.slice/...`). The Docker cgroup scopes exist on
disk under `/sys/fs/cgroup/system.slice/docker-*.scope`, but they never appear
in the exported metrics, and `container_memory_usage_bytes` carries no `name`
or `image` label at all, only a cgroup `id`.

So a rule like `container_memory_usage_bytes{name="obs-grafana"}` would match
nothing and silently never fire. Per-container alerting is therefore not
offered here. Probe-based checks cover service liveness instead, which is what
actually matters.

## Rules

11 rules in three groups:

- **host** (7): disk low and critical, memory low and critical, high load,
  reboot detection, and `HostMetricsMissing` so a dead node-exporter cannot
  quietly disable the other six.
- **scrape-targets** (1): any target with `up == 0`.
- **service-probes** (3): probe failing, probe slow, and `ServiceProbeMissing`
  so a deleted probe target cannot silence the others.

Two details worth copying:

- Disk rules aggregate `max by (device)`. node-exporter reports every
  mountpoint of the same btrfs pool, so without this one full disk fires four
  alerts.
- Memory rules use `MemAvailable`, not `MemFree`. Free memory on Linux is
  almost always low because the page cache uses it, and that is not a problem.

## Verifying the chain

Rules loading is not the same as alerts working. A broken pipeline also shows
zero alerts. The chain was proved end to end:

1. `promtool check rules` and `promtool test rules` (four unit tests, including
   a tmpfs case that must *not* fire).
2. All 11 rules `health=ok`, 9/9 probes `up` in Prometheus.
3. A synthetic alert posted to Alertmanager reached the relay and was forwarded.
4. A temporary always-firing rule added to Prometheus reached Alertmanager
   (`prometheus_notifications_sent_total` incremented, 0 errors), then the rule
   was reverted and the alert expired.

`./scripts/verify.sh` re-checks the parts that can be checked without firing
alerts: rules loaded, rules healthy, Alertmanager wired, relay healthy.

## Enabling Telegram

The relay defaults to `RELAY_DRY_RUN=1`: it accepts webhooks and logs them
without sending. That keeps the stack verifiable with no credentials.

```bash
# 1. Create a bot with @BotFather, copy the token
# 2. Message the bot once, then read your chat id:
curl -s "https://api.telegram.org/bot<token>/getUpdates" | python3 -m json.tool
# 3. Put both in .env and recreate the relay
TELEGRAM_BOT_TOKEN=...
TELEGRAM_CHAT_ID=...
docker compose -f stacks/alerting/docker-compose.yml --env-file .env up -d relay
```

The relay logs `configured=True` on start when both values are present.
