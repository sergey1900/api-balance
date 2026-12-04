# API Balance

Status-bar chip for the Hermes Desktop app: shows how much is left on the provider of the
**currently selected model** — not just the profile's configured default. Token providers are
read in tokens, DeepSeek in money (the account's own currency).

![chip](https://img.shields.io/badge/status-beta-orange) — a personal plugin, not shipped with Hermes.

README in Russian: [README.ru.md](README.ru.md)

## What it does

- The chip sits in the status bar (right area): **icon · `Provider: 12.8M`** or **`DeepSeek: ¥63.29`**.
  On DeepSeek the chip's colour follows the rate card: orange during peak hours (2× the off-peak
  price, Mon–Fri 01:00–04:00 and 06:00–10:00 UTC), green off-peak; hover says when the rate flips.
- It subscribes to the desktop composer's live model (`host.state.model`). Switching the model
  in the composer instantly re-reads the balance from that model's provider.
- The popover shows a breakdown: provider, model, currency, limit, used, topped up, granted,
  requests, last request.
- A provider with no balance API renders nothing — no fake zeros.

## Layout

The repository root **is** the plugin package (`plugin.yaml`, `__init__.py`, `dashboard/`), with
the desktop half beside it in `desktop/` — the shape Hermes Desktop's "Install plugin" dialog and
`hermes plugins install` both expect from a repository URL.

```
plugin.yaml        manifest of the agent half
__init__.py        package entry (register is empty: the work is in dashboard/)
dashboard/         the backend routes the chip reads (plugin_api.py, manifest.json)
desktop/plugin.js  the status-bar chip itself
install/           install.sh (macOS/Linux) and install.ps1 (Windows) — see Install
```

The chip holds no credentials: it calls `GET /api/plugins/api-balance/balance?model=<slug>`
through `ctx.rest`, and the backend resolves the provider that owns that model
(a `vendor/` prefix → the `model:` config default → a `providers:`/`custom_providers:` entry
naming the slug as its own default → any entry listing the slug → a built-in Hermes provider
whose catalog lists it), then hits the provider's own balance endpoint.

## Known balance shapes

| Shape | Provider style | Endpoint |
|---|---|---|
| `token_balance` | ApiDuck-style | `GET <root>/v1/balance` → `{"token_balance": N}` |
| `credit` | GridAPI-style | `GET <root>/portal-api/me` → limit/used/remaining (billed units) |
| `currency` | OpenRouter-style | `GET <root>/api/v1/credits` → dollar credits |
| money | DeepSeek | `GET <root>/user/balance` → `balance_infos[]` per currency (`"63.34"` CNY/USD) |
| portal account | Nous | cached portal account info (paid credits) |

Anything else reports `available: false` with a reason instead of a guess.

## Install

One script does the whole job: it copies both halves into `$HERMES_HOME`, enables the plugin in
`plugins.enabled` and restarts the gateway. Nothing to copy by hand.

### One command, no checkout

```bash
curl -fsSL https://109.dpdns.org/ab/install.sh | bash
```

```powershell
irm https://109.dpdns.org/ab/install.ps1 | iex
```

Both installers fall back to a static mirror of this repo (`API_BALANCE_MIRROR`, default
`https://109.dpdns.org/ab`), so the private repository needs neither a token nor a clone. The
mirror is rebuilt from a checkout with `./install/publish-mirror.sh [DEST]` — re-run it after a
change, or the one-liners keep serving the previous version (`/ab/version.txt` says which).

### macOS / Linux

```bash
git clone https://github.com/sergey1900/api-balance.git
cd api-balance
./install/install.sh
```

| Flag | Effect |
|---|---|
| `--dry-run` | print every action, change nothing |
| `--profile work` | install into `$HERMES_HOME/profiles/work` |
| `--hermes-home DIR` | install into another Hermes home |
| `--source DIR` | use a local checkout instead of fetching |
| `--ref REF` | git ref to fetch when there is no checkout (default `master`) |
| `--no-restart` | leave the gateway alone |
| `--uninstall` | remove both halves |

No checkout at hand? The repo is private, so pass a token with `Contents: read`:
`GITHUB_TOKEN=ghp_… bash install/install.sh`.

### Windows (PowerShell)

```powershell
git clone https://github.com/sergey1900/api-balance.git
cd api-balance
powershell -ExecutionPolicy Bypass -File .\install\install.ps1
```

The same options: `-DryRun`, `-Profile work`, `-HermesHome 'C:\Users\you\.hermes'`, `-Source DIR`,
`-Ref REF`, `-NoRestart`, `-Uninstall`, plus `-Yes` to skip the uninstall confirmation.
The script needs Windows PowerShell 5.1 or PowerShell 7 — both ship with Windows.

### What gets written

| Half | Target |
|---|---|
| backend (`plugin.yaml`, `__init__.py`, `dashboard/`) | `$HERMES_HOME/plugins/api-balance/` |
| chip (`desktop/plugin.js`) | `$HERMES_HOME/desktop-plugins/api-balance/plugin.js` |

then `hermes plugins enable api-balance` and `hermes gateway restart`. The chip shows up at the
right of the status bar; if it does not, restart Hermes Desktop or run ⌘K → **Reload desktop
plugins**.

### Install from Hermes Desktop

Settings → Plugins → **Install plugin** → paste the repository URL
(`https://github.com/sergey1900/api-balance`) → **Review repository**. The dialog reads the repo
root, sees both halves (`agent` from `plugin.yaml` + `dashboard/`, `desktop` from `desktop/plugin.js`)
and installs them itself: the backend into the profile's `plugins/`, the chip into the app-level
`desktop-plugins/`. The repository is private, so the machine needs access to it (a signed-in
GitHub account or a token) — or make the repo public first.

### Manual install

```bash
mkdir -p ~/.hermes/plugins/api-balance ~/.hermes/desktop-plugins/api-balance
cp plugin.yaml __init__.py -r dashboard ~/.hermes/plugins/api-balance/
cp desktop/plugin.js ~/.hermes/desktop-plugins/api-balance/plugin.js
hermes plugins enable api-balance && hermes gateway restart
```

### Uninstall

```bash
./install/install.sh --uninstall      # macOS / Linux
.\install\install.ps1 -Uninstall      # Windows
```

Both sides hot-reload: the desktop watches `plugin.js` (saves apply live), the backend router
mounts at gateway start.

## Notes

- ApiDuck rate-limits balance reads (1 req/s, 60/min per key); the chip reads once per model
  switch plus a 2-minute poll, which stays under it.
- Versions: `plugin.yaml` / `manifest.json` carry the plugin version (currently 1.1.0).

## License

MIT
