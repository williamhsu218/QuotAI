#!/usr/bin/env bash
set -euo pipefail

# Build a fixture-only renderer with its own preference domain. This script never
# launches, terminates, installs, or changes the production QuotAI application.
QUOTAI_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREVIEW_LANGUAGE="${1:-en}"
PREVIEW_OUTPUT_ROOT="${2:-$QUOTAI_ROOT/build/TokenThemePreview}"
case "$PREVIEW_LANGUAGE" in
  en|zh-Hans) ;;
  *) echo "usage: $0 [en|zh-Hans] [output-directory]" >&2; exit 2 ;;
esac

exec "$QUOTAI_ROOT/script/build_and_run.sh" --render-token-themes "$PREVIEW_LANGUAGE" "$PREVIEW_OUTPUT_ROOT"
