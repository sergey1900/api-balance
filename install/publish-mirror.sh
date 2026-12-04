#!/usr/bin/env bash
#
# Build the static mirror that makes the install one-liners work with no token
# and no checkout:
#
#   curl -fsSL https://<mirror>/install.sh | bash
#   irm https://<mirror>/install.ps1 | iex
#
# The mirror holds the two installers, the plugin tree as .tar.gz (bash) and
# .zip (PowerShell), and the bare chip for a chip-only install. The installers
# fall back to <mirror>/api-balance.tar.gz when this repo cannot be downloaded
# directly (it is private, and raw.githubusercontent does not take a token).
#
# Usage: ./install/publish-mirror.sh [DEST]
#   DEST defaults to $API_BALANCE_MIRROR_DIR, else /var/www/ab
#
# Re-run after every change you want the one-liners to pick up.

set -euo pipefail

DEST="${1:-${API_BALANCE_MIRROR_DIR:-/var/www/ab}}"
REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/api-balance-mirror.XXXXXX")
cleanup() { rm -rf "$STAGE"; return 0; }
trap cleanup EXIT INT TERM

mkdir -p "$STAGE/api-balance"
cp -R "$REPO_ROOT/plugin.yaml" "$REPO_ROOT/__init__.py" "$REPO_ROOT/dashboard" "$REPO_ROOT/desktop" "$STAGE/api-balance/"
rm -rf "$STAGE/api-balance/dashboard/__pycache__"
find "$STAGE" -name '._*' -delete 2>/dev/null || true

mkdir -p "$DEST"
tar -czf "$DEST/api-balance.tar.gz" -C "$STAGE" api-balance
python3 -m zipfile -c "$DEST/api-balance.zip" "$STAGE/api-balance" >/dev/null

cp "$REPO_ROOT/install/install.sh" "$REPO_ROOT/install/install.ps1" "$DEST/"
cp "$REPO_ROOT/desktop/plugin.js" "$DEST/plugin.js"
chmod 644 "$DEST"/*
chmod 755 "$DEST/install.sh"

# A git bundle of the same tree: "Install from file" wants a repository on disk, and a bundle is one
# file that clones like a repo — the token-free way to install on a machine that cannot reach the
# private repository.
git -C "$REPO_ROOT" bundle create "$DEST/api-balance.bundle" --all >/dev/null 2>&1 || true

VERSION=$(grep -m1 '^version:' "$REPO_ROOT/plugin.yaml" | sed -E 's/.*"([^"]+)".*/\1/; s/^version:[[:space:]]*//' || true)
COMMIT=$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)
printf '%s %s\n' "${VERSION:-unknown}" "$COMMIT" > "$DEST/version.txt"

echo "mirror -> $DEST (api-balance ${VERSION:-?} @ $COMMIT)"
ls -l "$DEST"
