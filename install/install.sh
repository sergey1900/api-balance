#!/usr/bin/env bash
#
# API Balance — installer for the Hermes Agent plugin (macOS and Linux).
#
# Installs BOTH halves of the plugin and turns it on:
#
#   agent-plugin/    -> $HERMES_HOME/plugins/api-balance/           backend routes
#   desktop-plugin/  -> $HERMES_HOME/desktop-plugins/api-balance/   status-bar chip
#
# then enables it in plugins.enabled and restarts the gateway.
#
# Usage:
#   ./install/install.sh                  # from a checkout
#   ./install/install.sh --dry-run        # show what would happen
#   ./install/install.sh --profile work   # install into a named profile
#   ./install/install.sh --uninstall      # remove it again
#   GITHUB_TOKEN=... bash install.sh      # no checkout: fetch the repo itself
#
# Works on macOS (bash 3.2) and Linux (bash 4/5). No dependencies beyond
# bash, curl and tar — rsync is used when present.

set -euo pipefail

REPO="${API_BALANCE_REPO:-sergey1900/api-balance}"
PLUGIN_ID="api-balance"
REF="${API_BALANCE_REF:-master}"
# Static mirror of this repo (installers, tarball, chip) — lets a one-liner work
# without a token on a private repo.
MIRROR="${API_BALANCE_MIRROR:-https://109.dpdns.org/ab}"

DRY=0
UNINSTALL=0
NO_RESTART=0
ASSUME_YES=0
HERMES_HOME_ARG=""
PROFILE=""
SOURCE=""

c_reset=""; c_bold=""; c_dim=""; c_red=""; c_green=""; c_yellow=""
if [ -t 1 ] && [ "${NO_COLOR:-}" = "" ]; then
  c_reset=$(printf '\033[0m'); c_bold=$(printf '\033[1m'); c_dim=$(printf '\033[2m')
  c_red=$(printf '\033[31m'); c_green=$(printf '\033[32m'); c_yellow=$(printf '\033[33m')
fi

say()  { printf '%s\n' "$*"; }
step() { printf '\n%s▸%s %s\n' "$c_bold" "$c_reset" "$*"; }
note() { printf '  %s%s%s\n' "$c_dim" "$*" "$c_reset"; }
ok()   { printf '%s✓%s %s\n' "$c_green" "$c_reset" "$*"; }
# A completed write: real under a normal run, announced under --dry-run.
done_() { if [ "$DRY" = 1 ]; then note "[dry-run] would: $*"; else ok "$*"; fi; }
warn() { printf '%s!%s %s\n' "$c_yellow" "$c_reset" "$*" >&2; }
die()  { printf '%s✗%s %s\n' "$c_red" "$c_reset" "$*" >&2; exit 1; }

# Run a command, or print it when --dry-run is set.
run() {
  if [ "$DRY" = 1 ]; then
    printf '  %s[dry-run] %s%s\n' "$c_dim" "$*" "$c_reset"
    return 0
  fi
  "$@"
}

usage() {
  cat <<'EOF'
API Balance — Hermes plugin installer (macOS / Linux)

Usage: install.sh [options]

Options:
  --uninstall            remove both halves of the plugin
  --dry-run              print every action, change nothing
  --hermes-home DIR      Hermes home to install into (default: $HERMES_HOME or ~/.hermes)
  --profile NAME         install into $HERMES_HOME/profiles/NAME instead of the default profile
  --source DIR           use a local checkout of the repo instead of fetching it
  --ref REF              git ref to fetch when there is no checkout (default: master)
  --no-restart           do not restart the gateway afterwards
  -y, --yes              do not ask for confirmation
  -h, --help             this help

Environment:
  HERMES_HOME            Hermes home (same as --hermes-home)
  GITHUB_TOKEN / GH_TOKEN  needed only when fetching this private repo without a checkout
  API_BALANCE_REF        same as --ref
  API_BALANCE_MIRROR     static mirror to fall back on (default https://109.dpdns.org/ab)

Examples:
  ./install/install.sh
  ./install/install.sh --profile work --no-restart
  ./install/install.sh --uninstall
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --uninstall) UNINSTALL=1 ;;
    --dry-run) DRY=1 ;;
    --no-restart) NO_RESTART=1 ;;
    -y|--yes) ASSUME_YES=1 ;;
    --hermes-home) shift; HERMES_HOME_ARG="${1:-}" ;;
    --hermes-home=*) HERMES_HOME_ARG="${1#*=}" ;;
    --profile) shift; PROFILE="${1:-}" ;;
    --profile=*) PROFILE="${1#*=}" ;;
    --source) shift; SOURCE="${1:-}" ;;
    --source=*) SOURCE="${1#*=}" ;;
    --ref) shift; REF="${1:-}" ;;
    --ref=*) REF="${1#*=}" ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
  shift
done

# ── paths ────────────────────────────────────────────────────────────────────

# ~ and ~/x given as an argument are the user's, not the shell's.
expand_tilde() {
  case "$1" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

if [ -n "$HERMES_HOME_ARG" ]; then
  HH=$(expand_tilde "$HERMES_HOME_ARG")
elif [ -n "${HERMES_HOME:-}" ]; then
  HH=$(expand_tilde "$HERMES_HOME")
else
  HH="$HOME/.hermes"
fi
if [ -n "$PROFILE" ]; then
  HH="$HH/profiles/$PROFILE"
fi
PKG_DIR="$HH/plugins/$PLUGIN_ID"
CHIP_DIR="$HH/desktop-plugins/$PLUGIN_ID"

# The hermes CLI lives in PATH for shell installs, but a desktop-only install may not have it.
find_hermes() {
  if command -v hermes >/dev/null 2>&1; then
    command -v hermes
    return 0
  fi
  for candidate in "$HOME/.local/bin/hermes" "$HH/bin/hermes" "$HH/hermes-agent/.hermes/bin/hermes"; do
    if [ -x "$candidate" ]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}
HERMES_BIN=$(find_hermes || true)

# Repo root of this script: <repo>/install/install.sh
SCRIPT_PATH="${BASH_SOURCE[0]:-}"
REPO_ROOT=""
if [ -n "$SCRIPT_PATH" ] && [ -f "$SCRIPT_PATH" ]; then
  script_dir=$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)
  REPO_ROOT=$(cd -- "$script_dir/.." && pwd -P)
fi

# ── source: local checkout, or fetch the repo ────────────────────────────────

TMP_DIR=""
cleanup() { [ -n "$TMP_DIR" ] && rm -rf "$TMP_DIR"; return 0; }
trap cleanup EXIT INT TERM

fetch_repo() {
  token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
  TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/api-balance.XXXXXX") || die "cannot create a temp directory"
  archive="$TMP_DIR/repo.tar.gz"

  if [ -n "$token" ]; then
    curl -fsSL --retry 3 \
      -H "Authorization: Bearer $token" \
      -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/$REPO/tarball/$REF" -o "$archive" \
      || die "could not download $REPO@$REF (check GITHUB_TOKEN and --ref)"
  else
    # Public repo: straight from GitHub. Private: the published mirror carries the
    # same tree, so a one-liner needs neither a token nor a checkout.
    if ! curl -fsSL --retry 2 "https://codeload.github.com/$REPO/tar.gz/$REF" -o "$archive" 2>/dev/null; then
      curl -fsSL --retry 2 "$MIRROR/api-balance.tar.gz" -o "$archive" \
        || die "could not download $REPO@$REF: the repo is private and $MIRROR/api-balance.tar.gz is unreachable.
  Set GITHUB_TOKEN (Contents: read), or run this from a checkout."
    fi
  fi

  tar -xzf "$archive" -C "$TMP_DIR" || die "could not unpack the archive"
  for dir in "$TMP_DIR"/*/; do
    if [ -f "$dir/agent-plugin/plugin.yaml" ]; then
      printf '%s' "${dir%/}"
      return 0
    fi
  done
  die "the archive has no agent-plugin/plugin.yaml"
}

if [ -n "$SOURCE" ]; then
  SRC=$(expand_tilde "$SOURCE")
  [ -f "$SRC/agent-plugin/plugin.yaml" ] || die "--source $SRC is not an api-balance checkout"
elif [ -n "$REPO_ROOT" ] && [ -f "$REPO_ROOT/agent-plugin/plugin.yaml" ]; then
  SRC="$REPO_ROOT"
elif [ -f "$PWD/agent-plugin/plugin.yaml" ]; then
  SRC="$PWD"
else
  SRC=""
fi

# ── preflight ────────────────────────────────────────────────────────────────

if [ -z "$HERMES_BIN" ] && [ ! -d "$HH" ]; then
  die "Hermes Agent not found: no 'hermes' in PATH and no $HH.
  Install Hermes first: curl -fsSL https://hermes-agent.nousresearch.com/install.sh | bash
  (or point this script at an existing home with --hermes-home DIR)"
fi

# ── uninstall ────────────────────────────────────────────────────────────────

restart_gateway() {
  if [ "$NO_RESTART" = 1 ]; then
    note "gateway restart skipped (--no-restart)"
    return 0
  fi
  if [ -z "$HERMES_BIN" ]; then
    warn "no hermes CLI found: restart the gateway yourself so the backend reloads"
    return 0
  fi
  step "Restarting the gateway"
  if [ "$DRY" = 1 ]; then
    printf '  %s[dry-run] %s gateway restart -y%s\n' "$c_dim" "$HERMES_BIN" "$c_reset"
    return 0
  fi
  if "$HERMES_BIN" gateway restart -y >/dev/null 2>&1; then
    ok "gateway restarted"
  else
    warn "gateway restart failed (no service installed?) — start Hermes Desktop and it loads the plugin"
  fi
}

if [ "$UNINSTALL" = 1 ]; then
  step "Removing API Balance from $HH"
  if [ "$DRY" = 0 ] && [ "$ASSUME_YES" = 0 ]; then
    if [ ! -t 0 ]; then
      # A piped run has no stdin left to ask on; deleting without a yes would be silent.
      die "refusing to uninstall in a non-interactive shell without confirmation: add -y"
    fi
    printf 'Remove %s and %s? [y/N] ' "$PKG_DIR" "$CHIP_DIR"
    read -r answer
    case "$answer" in y|Y|yes|YES) ;; *) die "cancelled" ;; esac
  fi
  if [ -n "$HERMES_BIN" ] && [ -d "$PKG_DIR" ]; then
    # Handles plugins.enabled bookkeeping and install metadata.
    run "$HERMES_BIN" plugins remove "$PLUGIN_ID" >/dev/null 2>&1 || true
  fi
  if [ -d "$PKG_DIR" ]; then run rm -rf "$PKG_DIR"; fi
  if [ -d "$CHIP_DIR" ]; then run rm -rf "$CHIP_DIR"; fi
  done_ "removed"
  restart_gateway
  say ""
  if [ "$DRY" = 1 ]; then
    note "Dry run: nothing was changed."
    exit 0
  fi
  say "Hermes Desktop: the chip disappears once the gateway is back. If it lingers,"
  say "run ⌘K → Reload desktop plugins."
  exit 0
fi

# ── install ──────────────────────────────────────────────────────────────────

if [ -z "$SRC" ]; then
  step "Fetching $REPO@$REF"
  SRC=$(fetch_repo)
  ok "downloaded to $SRC"
fi

VERSION=$(grep -m1 '^version:' "$SRC/agent-plugin/plugin.yaml" | sed -E 's/.*"([^"]+)".*/\1/; s/^version:[[:space:]]*//' || true)
[ -n "$VERSION" ] || VERSION="unknown"

step "Installing API Balance $VERSION into $HH"

run mkdir -p "$PKG_DIR" "$CHIP_DIR"

# Backend half. rsync keeps the target clean without touching a .git from
# `hermes plugins install`; cp -R is the fallback when rsync is missing.
if command -v rsync >/dev/null 2>&1; then
  run rsync -a --delete --exclude '.git/' --exclude '__pycache__/' "$SRC/agent-plugin/" "$PKG_DIR/"
else
  run cp -R "$SRC/agent-plugin/." "$PKG_DIR/"
  if [ "$DRY" = 0 ]; then
    find "$PKG_DIR" -type d -name '__pycache__' -prune -exec rm -rf {} + 2>/dev/null || true
    find "$PKG_DIR" -name '._*' -delete 2>/dev/null || true
  fi
  note "rsync not found: files copied over the old install (stale files may remain)"
fi
done_ "backend  -> $PKG_DIR"

# Desktop half. A standalone chip under desktop-plugins/ loads enabled by
# default; the .hermes-package.json marker would flip it to opt-in, so drop it.
run cp "$SRC/desktop-plugin/plugin.js" "$CHIP_DIR/plugin.js"
run rm -f "$CHIP_DIR/.hermes-package.json"
done_ "chip     -> $CHIP_DIR/plugin.js"

# The chip is the desktop half; a plugins/<id>/desktop/ copy would make the
# loader adopt the folder and turn the chip off until the user toggles it.
if [ -d "$PKG_DIR/desktop" ]; then
  warn "removing $PKG_DIR/desktop (the chip belongs in desktop-plugins/, not in the package)"
  run rm -rf "$PKG_DIR/desktop"
fi

step "Enabling the plugin"
if [ -n "$HERMES_BIN" ]; then
  if [ "$DRY" = 1 ]; then
    printf '  %s[dry-run] %s plugins enable %s%s\n' "$c_dim" "$HERMES_BIN" "$PLUGIN_ID" "$c_reset"
  elif out=$("$HERMES_BIN" plugins enable "$PLUGIN_ID" 2>&1); then
    ok "enabled in plugins.enabled"
  else
    warn "could not enable automatically:"
    printf '%s\n' "$out" | sed 's/^/    /'
    note "enable it yourself: hermes plugins enable $PLUGIN_ID"
  fi
else
  warn "no hermes CLI found — add '$PLUGIN_ID' to plugins.enabled in $HH/config.yaml yourself"
fi

# Post-check: both halves on disk before we restart anything.
if [ "$DRY" = 0 ]; then
  [ -f "$PKG_DIR/plugin.yaml" ] || die "backend half is missing after install"
  [ -f "$PKG_DIR/dashboard/plugin_api.py" ] || die "backend route file is missing after install"
  [ -f "$CHIP_DIR/plugin.js" ] || die "desktop chip is missing after install"
  if command -v node >/dev/null 2>&1; then
    node --check "$CHIP_DIR/plugin.js" >/dev/null 2>&1 || warn "node --check reported a problem in plugin.js"
  fi
fi

restart_gateway

say ""
if [ "$DRY" = 1 ]; then
  note "Dry run: nothing was changed."
  exit 0
fi
ok "API Balance $VERSION installed"
say ""
say "Next:"
say "  1. The chip appears at the right of the status bar (◈ Provider 12.3M)."
say "  2. Click it to refresh; hover for provider, model and spend details."
say "  3. Nothing shows? Restart Hermes Desktop, or ⌘K → Reload desktop plugins."
say "  4. A provider without a balance endpoint is hidden on purpose — no fake zeros."
