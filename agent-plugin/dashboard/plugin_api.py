"""Backend for the API Balance status-bar chip.

One job: answer "how many tokens are left on the provider this profile runs on?" as JSON, so
the desktop chip never holds a credential or talks to a provider directly.

Balance lookups are per-provider and best-effort. Three shapes are known today:

* ``token_balance``    — ApiDuck-style ``GET /v1/balance`` (``{"object":"balance","token_balance":N}``).
* ``credit``           — GridAPI-style ``GET /portal-api/me`` (``limit``/``used``/``remaining`` in
                         "billed" token units, not raw tokens).
* ``currency``         — OpenRouter-style ``GET /api/v1/credits`` (dollar credits).

A provider that matches none of these reports ``available: false`` with a reason instead of a
guess — the chip then shows nothing, which is the contract the user asked for ("if available").
"""

from __future__ import annotations

import json
import os
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Optional

from fastapi import APIRouter, Request

router = APIRouter()

_TIMEOUT = 10


# ── credentials ──────────────────────────────────────────────────────────────────────────────


def _env_value(name: str) -> Optional[str]:
    """``name`` from the process env, else the profile's ``.env`` (the gateway loads it, a route
    that runs before secret expansion may not have it)."""
    value = os.environ.get(name, "").strip()
    if value:
        return value
    try:
        from hermes_constants import get_hermes_home  # type: ignore

        env_file = Path(get_hermes_home()) / ".env"
        if env_file.is_file():
            for line in env_file.read_text(encoding="utf-8", errors="replace").splitlines():
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, _, raw = line.partition("=")
                if key.strip() == name:
                    return raw.strip().strip('"').strip("'")
    except Exception:  # noqa: BLE001 - a missing .env is not an error here
        pass
    return None


def _config() -> dict[str, Any]:
    try:
        from hermes_cli.config import load_config_readonly  # type: ignore

        config = load_config_readonly()
        return config if isinstance(config, dict) else {}
    except Exception:  # noqa: BLE001 - no config means no provider to report
        return {}


def _entry_models(entry: dict[str, Any]) -> set[str]:
    """The model ids a provider entry can serve: its ``model`` pick plus any ``models`` map."""
    models: set[str] = set()
    pick = str(entry.get("model") or "").strip()
    if pick:
        models.add(pick)
    listing = entry.get("models")
    if isinstance(listing, dict):
        models.update(str(name) for name in listing)
    elif isinstance(listing, list):
        models.update(str(name) for name in listing)
    return models


def _entry_default(entry: dict[str, Any]) -> str:
    """The model a provider entry names as ITS default (``model`` or ``default_model``)."""
    return str(entry.get("model") or entry.get("default_model") or "").strip()


def _active_provider(config: dict[str, Any], requested_model: str = "") -> tuple[str, str, Optional[str]]:
    """``(provider_key, base_url, api_key)`` for the model the user is actually running.

    Mirrors what a turn would resolve: ``model.default`` + ``model.provider``, with the provider's
    own ``providers.<key>`` entry (or ``custom_providers`` match) supplying the endpoint and the
    key env var. Never picks a provider the profile is not configured for.

    ``requested_model`` — the model slug the desktop composer currently shows. The chip asks for
    THAT model's balance, not the config default: a session running an Apiduck model must read
    Apiduck's key even though ``model:`` still points at the config default. Resolution order:
    the config default block on an exact match, then a ``providers:``/``custom_providers:`` entry
    naming the slug as its own default, then any entry that merely lists the slug; anything else
    falls back to the config default (the chip then reports what it actually read).
    """  # noqa: D205
    model_cfg = config.get("model") if isinstance(config.get("model"), dict) else {}
    key = str(model_cfg.get("provider") or "").strip()
    base_url = str(model_cfg.get("base_url") or "").strip()
    key_env = str(model_cfg.get("key_env") or "").strip()
    want = (requested_model or "").strip()

    def apply(entry: dict[str, Any], entry_key: str = "custom") -> None:
        nonlocal key, base_url, key_env
        key = entry_key
        base_url = str(entry.get("base_url") or base_url).strip()
        key_env = str(entry.get("key_env") or key_env).strip()

    # The config default block is the owner of its own default model.
    if want and want != str(model_cfg.get("default") or "").strip():
        customs = config.get("custom_providers")
        entries: list[tuple[str, dict[str, Any]]] = [
            ("custom", c) for c in (customs if isinstance(customs, list) else []) if isinstance(c, dict)
        ]
        providers_map = config.get("providers")
        entries += [(str(name), e) for name, e in (providers_map.items() if isinstance(providers_map, dict) else [])
                    if isinstance(e, dict)]
        # Exact defaults first: a slug both providers list resolves to the one that claims it.
        for entry_key, entry in entries:
            if _entry_default(entry) == want:
                apply(entry, entry_key)
                break
        else:
            for entry_key, entry in entries:
                if want in _entry_models(entry):
                    apply(entry, entry_key)
                    break

    providers = config.get("providers") if isinstance(config.get("providers"), dict) else {}
    entry = providers.get(key) if isinstance(providers.get(key), dict) else {}
    if entry:
        base_url = str(entry.get("base_url") or base_url).strip()
        key_env = str(entry.get("key_env") or key_env).strip()

    # ``provider: custom`` names one of ``custom_providers`` by base_url (the SDK's own binding).
    if not entry:
        customs = config.get("custom_providers")
        for custom in customs if isinstance(customs, list) else []:
            if not isinstance(custom, dict):
                continue
            if key not in ("", "custom") and str(custom.get("name") or "") != key:
                continue
            if base_url and str(custom.get("base_url") or "").strip() != base_url:
                continue
            base_url = str(custom.get("base_url") or base_url).strip()
            key_env = str(custom.get("key_env") or key_env).strip()
            break

    api_key = _env_value(key_env) if key_env else None
    return (key or "unknown", base_url.rstrip("/"), api_key)


# ── HTTP ─────────────────────────────────────────────────────────────────────────────────────


def _get_json(url: str, api_key: Optional[str]) -> tuple[Optional[dict], Optional[str]]:
    headers = {"Accept": "application/json", "User-Agent": "hermes-api-balance/1.1"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    try:
        request = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(request, timeout=_TIMEOUT) as response:
            payload = json.loads(response.read().decode("utf-8", "replace"))
            return (payload if isinstance(payload, dict) else None), None
    except urllib.error.HTTPError as exc:
        return None, f"HTTP {exc.code}"
    except Exception as exc:  # noqa: BLE001 - any transport failure reads as "unavailable"
        return None, type(exc).__name__


def _hint(payload: dict) -> str:
    for key in ("units_hint", "hint", "note"):
        value = payload.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return ""


# ── provider shapes ──────────────────────────────────────────────────────────────────────────


def _balance_token_shape(base_url: str, api_key: Optional[str]) -> Optional[dict]:
    """ApiDuck: ``GET <base>/balance`` right beside the OpenAI-compatible ``/v1``."""
    root = base_url[:-3] if base_url.endswith("/v1") else base_url
    for path in (f"{root}/v1/balance", f"{root}/balance"):
        payload, error = _get_json(path, api_key)
        if payload and isinstance(payload.get("token_balance"), (int, float)):
            return {
                "available": True,
                "kind": "tokens",
                "remaining": float(payload["token_balance"]),
                "total": None,
                "used": None,
                "unit": "tokens",
                "endpoint": path,
                "hint": _hint(payload),
            }
        if error and error.startswith("HTTP 401"):
            return {"available": False, "reason": "unauthorized", "endpoint": path}
    return None


def _balance_credit_shape(base_url: str, api_key: Optional[str]) -> Optional[dict]:
    """GridAPI: ``GET <root>/portal-api/me`` → limit/used/remaining in billed token units."""
    root = base_url[:-3] if base_url.endswith("/v1") else base_url
    path = f"{root}/portal-api/me"
    payload, error = _get_json(path, api_key)
    if payload is None:
        if error and error.startswith("HTTP 401"):
            return {"available": False, "reason": "unauthorized", "endpoint": path}
        return None
    remaining = payload.get("remaining_billed", payload.get("remaining"))
    if not isinstance(remaining, (int, float)):
        return None
    used = payload.get("used_billed", payload.get("used"))
    limit = payload.get("limit_billed", payload.get("limit"))
    return {
        "available": True,
        "kind": "billed",
        "remaining": float(remaining),
        "used": float(used) if isinstance(used, (int, float)) else None,
        "total": float(limit) if isinstance(limit, (int, float)) else None,
        "unit": str(payload.get("units") or "billed"),
        "label": str(payload.get("name") or ""),
        "endpoint": path,
        "hint": _hint(payload),
        "requests": payload.get("requests_count"),
        "last_used_at": payload.get("last_used_at"),
    }


def _balance_currency_shape(base_url: str, api_key: Optional[str]) -> Optional[dict]:
    """OpenRouter: ``GET <root>/api/v1/credits`` → dollar credits."""
    root = base_url[:-3] if base_url.endswith("/v1") else base_url
    path = f"{root}/api/v1/credits"
    payload, error = _get_json(path, api_key)
    if payload is None:
        if error and error.startswith("HTTP 401"):
            return {"available": False, "reason": "unauthorized", "endpoint": path}
        return None
    data = payload.get("data") if isinstance(payload.get("data"), dict) else payload
    total = data.get("total_credits")
    used = data.get("total_usage")
    if not isinstance(total, (int, float)) or not isinstance(used, (int, float)):
        return None
    return {
        "available": True,
        "kind": "currency",
        "remaining": float(total) - float(used),
        "used": float(used),
        "total": float(total),
        "unit": "usd",
        "endpoint": path,
    }


def _nous_shape(api_key: Optional[str], config: dict[str, Any]) -> Optional[dict]:
    """Nous portal: the same account read ``/usage`` uses (subscription + credit balances)."""
    try:
        from hermes_cli.nous_account import cached_nous_portal_account_info  # type: ignore

        info = cached_nous_portal_account_info(any_age=True)
    except Exception:  # noqa: BLE001 - no portal account is a normal state
        info = None
    if info is None:
        return None
    access = getattr(info, "paid_service_access_info", None)
    remaining = getattr(access, "total_usable_credits", None) if access else None
    if not isinstance(remaining, (int, float)):
        return None
    return {
        "available": True,
        "kind": "currency",
        "remaining": float(remaining),
        "used": None,
        "total": None,
        "unit": "usd",
        "endpoint": "portal.nousresearch.com/api/oauth/account",
        "label": getattr(info, "org_name", None) or getattr(info, "email", None) or "Nous",
    }


_SHAPES = (_balance_token_shape, _balance_credit_shape, _balance_currency_shape)


def _read_balance(requested_model: str = "") -> dict[str, Any]:
    config = _config()
    provider, base_url, api_key = _active_provider(config, requested_model)
    model_cfg = config.get("model") if isinstance(config.get("model"), dict) else {}
    result: dict[str, Any] = {
        "provider": provider,
        "model": (requested_model or "").strip() or str(model_cfg.get("default") or ""),
        "base_url": base_url,
        "available": False,
    }
    # Display name for the chip: the entry's own ``name`` (``GridAPI``, ``ApiDuck``), not the
    # raw key (``gridapi`` / ``apiduck-servepics-com``).
    label = ""
    providers_map = config.get("providers")
    if isinstance(providers_map, dict) and isinstance(providers_map.get(provider), dict):
        label = str(providers_map[provider].get("name") or "").strip()
    if not label:
        customs = config.get("custom_providers")
        for custom in customs if isinstance(customs, list) else []:
            if isinstance(custom, dict) and str(custom.get("base_url") or "").rstrip("/") == base_url:
                label = str(custom.get("name") or "").strip()
                break
    result["provider_label"] = label or provider
    if not base_url:
        result["reason"] = "no_endpoint"
        return result
    if not api_key:
        result["reason"] = "no_key"
        return result

    if provider in ("nous", "") or "portal.nousresearch.com" in base_url or "api.nousresearch.com" in base_url:
        nous = _nous_shape(api_key, config)
        if nous:
            result.update(nous)
            result["available"] = True
            return result

    refused: Optional[dict] = None
    for shape in _SHAPES:
        found = shape(base_url, api_key)
        if found is None:
            continue
        if found.get("available"):
            result.update(found)
            result["available"] = True
            return result
        refused = refused or found
    result.update(refused or {"reason": "unsupported_provider"})
    return result


@router.get("/balance")
async def balance(model: str = "") -> dict:
    """``GET /api/plugins/api-balance/balance`` — the chip's one read.

    ``?model=<slug>`` — the model the desktop composer currently shows; the balance is read from
    the provider that owns THAT model, not the config default. Blocking HTTP runs in a worker
    thread so a slow provider never holds the gateway loop.
    """
    import asyncio
    try:
        return await asyncio.wait_for(asyncio.to_thread(_read_balance, model), timeout=_TIMEOUT + 5)
    except Exception as exc:  # noqa: BLE001 - the chip renders the reason, never a 500
        return {"available": False, "reason": type(exc).__name__}


@router.get("/providers")
async def providers(request: Request) -> dict:
    """Diagnostics: the configured providers and whether each has a usable key (never the key)."""
    config = _config()
    model_cfg = config.get("model") if isinstance(config.get("model"), dict) else {}
    entries: list[dict[str, Any]] = []
    providers = config.get("providers") if isinstance(config.get("providers"), dict) else {}
    for name, entry in providers.items():
        if not isinstance(entry, dict):
            continue
        key_env = str(entry.get("key_env") or "")
        entries.append({
            "name": name,
            "base_url": str(entry.get("base_url") or ""),
            "key": bool(_env_value(key_env)) if key_env else False,
        })
    customs = config.get("custom_providers")
    for custom in customs if isinstance(customs, list) else []:
        if isinstance(custom, dict):
            key_env = str(custom.get("key_env") or "")
            entries.append({
                "name": str(custom.get("name") or "custom"),
                "base_url": str(custom.get("base_url") or ""),
                "key": bool(_env_value(key_env)) if key_env else False,
                "custom": True,
            })
    return {"active": str(model_cfg.get("provider") or ""), "providers": entries}
