# API Balance

Status-bar chip for the Hermes Desktop app: shows how many tokens are left on the provider of
the **currently selected model** — not just the profile's configured default.

![chip](https://img.shields.io/badge/status-beta-orange) — a personal plugin, not shipped with Hermes.

README in Russian: [README.ru.md](README.ru.md)

## What it does

- The chip sits in the status bar (right area): **icon · `Provider: 12.8M`**.
- It subscribes to the desktop composer's live model (`host.state.model`). Switching the model
  in the composer instantly re-reads the balance from that model's provider.
- The popover shows a breakdown: provider, model, limit, used, requests, last request.
- A provider with no balance API renders nothing — no fake zeros.

## Layout

```
desktop-plugin/    ~/.hermes/desktop-plugins/api-balance/plugin.js — the chip itself
agent-plugin/      ~/.hermes/plugins/api-balance/ — the backend the chip reads
```

The chip holds no credentials: it calls `GET /api/plugins/api-balance/balance?model=<slug>`
through `ctx.rest`, and the backend resolves the provider that owns that model
(`model:` config default → a `providers:`/`custom_providers:` entry naming the slug as its own
default → any entry listing the slug), then hits the provider's own balance endpoint.

## Known balance shapes

| Shape | Provider style | Endpoint |
|---|---|---|
| `token_balance` | ApiDuck-style | `GET <root>/v1/balance` → `{"token_balance": N}` |
| `credit` | GridAPI-style | `GET <root>/portal-api/me` → limit/used/remaining (billed units) |
| `currency` | OpenRouter-style | `GET <root>/api/v1/credits` → dollar credits |
| portal account | Nous | cached portal account info (paid credits) |

Anything else reports `available: false` with a reason instead of a guess.

## Install

Copy the halves in place and enable the plugin:

```bash
cp -r desktop-plugin ~/.hermes/desktop-plugins/api-balance
cp -r agent-plugin ~/.hermes/plugins/api-balance
# then add `api-balance` to plugins.enabled in ~/.hermes/config.yaml and restart the gateway
```

Both sides hot-reload: the desktop watches `plugin.js` (saves apply live), the backend router
mounts at gateway start.

## Notes

- ApiDuck rate-limits balance reads (1 req/s, 60/min per key); the chip reads once per model
  switch plus a 2-minute poll, which stays under it.
- Versions: `plugin.yaml` / `manifest.json` carry the plugin version (currently 1.1.0).

## License

MIT
