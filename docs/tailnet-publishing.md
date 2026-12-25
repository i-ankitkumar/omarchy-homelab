# Tailnet publishing

Every service here is reachable only inside the tailnet. Nothing is exposed to
the public internet and nothing is exposed to the home LAN.

Examples below use placeholders. Substitute your own values:

| Placeholder | What it is | How to find it |
|---|---|---|
| `<TAILNET_IP>` | This host's tailnet address | `tailscale ip -4` |
| `<TS_HOSTNAME>` | The `*.ts.net` name Tailscale assigned | `tailscale status` |
| `<LAN_ZONE>` | The zone CoreDNS serves | your choice, e.g. `homelab.lan` |

## The three layers

```
Mac / phone  --WireGuard-->  tailnet address <TAILNET_IP>
                                 |
                    CoreDNS :53   authoritative for <LAN_ZONE>
                    Caddy   :80   host-based routing, bound to the tailnet IP
                                 |
                    127.0.0.1:<port>  the actual service
```

1. **Tailscale split DNS** points `<LAN_ZONE>` at this host's nameserver.
2. **CoreDNS** answers `*.<LAN_ZONE>` from a hosts file, bound to the tailnet
   address only so it never collides with `systemd-resolved` on `127.0.0.53`.
3. **Caddy** routes by `Host` header to a loopback port, bound to the tailnet
   address only.

## Why bind the tailnet address, never `0.0.0.0`

A `0.0.0.0` listener also answers on the home LAN, which is a different trust
boundary: every device on the Wi-Fi can reach it, including guests. The LAN is
not the tailnet.

`./scripts/verify.sh` fails if any stack port is bound to `0.0.0.0`. That
check is tested in both directions, with a deliberate listener and without,
because a check never seen failing is not a check.

## Adding a name

**1. DNS record.** Add a line to the CoreDNS hosts file:

```
<TAILNET_IP>  newservice.<LAN_ZONE>
```

Then **restart the DNS container**. The CoreDNS `hosts` plugin reads the file
once at startup and does not watch it. A new record is invisible until the
restart, and the failure looks like a broken proxy rather than a stale zone.

**2. Caddy vhost.** Add a site block:

```caddyfile
http://newservice.<LAN_ZONE>:80 {
    bind <TAILNET_IP>
    reverse_proxy 127.0.0.1:<port>
}
```

Validate before restarting. With `admin off` there is no API reload, so a
restart is required, and a bad config takes every site down:

```bash
docker exec caddy caddy validate --config /etc/caddy/Caddyfile
docker restart caddy
```

**3. Verify.** Resolution and routing are separate failures:

```bash
# routing, bypassing DNS entirely: proves Caddy and the backend
curl -s -o /dev/null -w '%{http_code}\n' \
  -H 'Host: newservice.<LAN_ZONE>' http://<TAILNET_IP>/

# DNS, from the peer device (see below for why not dig)
```

If the first works and name resolution does not, it is DNS, not the proxy.

On the host there is usually no `dig`. A raw UDP query works, or check the
CoreDNS log:

```bash
docker logs lan-dns | tail -5
```

From macOS, `dig` is **not** a test of split DNS: it reads `/etc/resolv.conf`
and never sees Tailscale's scoped resolver, so it returns nothing while
browsers resolve fine. Use `dscacheutil -q host -a name <name>` instead.

## Apps that validate the Host header

Some apps reject unfamiliar `Host` values, which reads like a proxy fault.
The fix is to rewrite the header upstream to a name the app already trusts:

```caddyfile
reverse_proxy 127.0.0.1:5173 {
    header_up Host <TS_HOSTNAME>
}
```

Apps with an origin allowlist usually need `header_up Origin` as well, or the
page loads and the websocket quietly 403s. Check the app's own validation
before blaming the proxy: `curl -H 'Host: <name>' http://127.0.0.1:<port>/`
localises the fault in one call.

An authenticated dashboard often answers `400 Invalid Host header` rather than
a redirect, so a `302` on `/` can look healthy while every real request fails.

## Public names without public exposure

A name under a domain you own can get a real Let's Encrypt certificate via
DNS-01, with no inbound port and no CA trust step on the client. The A record
is DNS-only and points at the CGNAT tailnet address, so the name resolves
everywhere but only tailnet peers can connect.

This needs a Caddy build with the Cloudflare DNS module; the stock image has
no `dns.providers.*` and the config fails to load. Keep ACME state on a
volume, or a recreate re-requests the certificate and walks into rate limits.
Never put the token on a `docker run` command line, where `ps` shows it: use
an `--env-file` with mode 600.

## Plain HTTP inside the tailnet is deliberate

Traffic is already inside WireGuard. TLS for a name no public CA will issue
for only buys a CA-trust chore on every client. The exception is a native
client that refuses a non-localhost server over http, which overrules this.
