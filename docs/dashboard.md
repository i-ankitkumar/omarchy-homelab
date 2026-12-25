# Dashboard

Homepage gives every service a link on one page, so the names do not have to be
remembered. Nothing depends on it.

## Host validation: documented, not trusted

`HOMEPAGE_ALLOWED_HOSTS` is set in the compose file, and it does nothing.

Tested on 2026-12-25 against both `v0.9.13` and `v0.10.1`. In both images
`server.js` contains no host check, `next.config.js` sets no `allowedHosts`, and
every `Host` value returns 200:

```
Host: home.omarchy.lan   -> 200
Host: evil.example.com   -> 200
Host: localhost:3002     -> 200
```

The `v0.9.13` tag also reports version `0.9.6` in its own `package.json`, so the
tag does not tell you the version.

The variable is kept for forward compatibility, with a comment saying it is a
no-op. **Do not rely on it as a control.** The actual protection is structural:

- the container binds `127.0.0.1:3002`, not `0.0.0.0`
- Caddy binds the tailnet address only
- `verify.sh` fails if either changes

Re-test if you bump the image.

## No docker socket, no API keys

Homepage's container widgets need `/var/run/docker.sock`, which is effectively
root on the host, in exchange for showing container stats on a bookmark page.
`widgets.yaml` is deliberately empty of credentials for the same reason a
public repo should not carry per-host secrets to render a clock.

Static links are enough. If you want widgets locally, add them to your own
`.env` and config; both are gitignored.

## Config files

| File | Purpose |
|---|---|
| `settings.yaml` | Layout, theme, title |
| `services.yaml` | The links, grouped |
| `widgets.yaml` | Empty by design |
| `bookmarks.yaml` | External links |

Homepage writes `docker.yaml` and `kubernetes.yaml` into the mounted config
directory on first boot. Both are commented-out samples, and both are
gitignored.

## A note on rendering

Homepage is a Next.js app that renders client-side, so `curl` on `/` returns
the shell without service names. The config is served from `/api/services`:

```bash
curl -s -H 'Host: home.omarchy.lan' http://127.0.0.1:3002/api/services
```

An empty result there is a real config problem. An empty result from `/` is not.
