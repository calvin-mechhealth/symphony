#!/usr/bin/env bash
set -euo pipefail

if [ "${WSL_DISTRO_NAME:-}" != "VM2" ]; then
  echo "This runner is intended to run inside the VM2 WSL2 distro." >&2
  exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ELIXIR_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
WORKFLOW="$ELIXIR_DIR/WORKFLOW.github.mechanistic-health-platform.md"
MISE_BIN="${MISE_BIN:-$HOME/.local/bin/mise}"

cd "$ELIXIR_DIR"

if ! command -v gh >/dev/null 2>&1; then
  echo "GitHub CLI is missing from VM2 PATH." >&2
  exit 1
fi

if ! command -v codex >/dev/null 2>&1; then
  echo "Codex CLI is missing from VM2 PATH." >&2
  exit 1
fi

if [ ! -x "$MISE_BIN" ]; then
  echo "mise is missing or not executable at $MISE_BIN." >&2
  exit 1
fi

if ! gh auth status -h github.com >/dev/null 2>&1; then
  echo "GitHub CLI is not authenticated for github.com in VM2." >&2
  exit 1
fi

export GITHUB_TOKEN="${GITHUB_TOKEN:-$(gh auth token -h github.com)}"

exec "$MISE_BIN" exec -- ./bin/symphony \
  --i-understand-that-this-will-be-running-without-the-usual-guardrails \
  "$WORKFLOW"
