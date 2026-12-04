#!/usr/bin/env bash
# Build the Connect IQ Store package (.iq) for this data field.
#
# Works locally and in CI (.github/workflows/release.yml). Requirements:
#   - monkeyc on PATH (Connect IQ SDK installed and its bin/ on PATH)
#   - device definitions for every product in manifest.xml
#     (SDK Manager, or: connect-iq-sdk-manager device download --manifest=manifest.xml)
#   - a developer key: CIQ_KEY env var, else the SDK default location
#
# The .iq is an export (release) build for ALL products in the manifest.
# Per-device .prg sideload builds stay the manual monkeyc -d flow in README.
set -euo pipefail
cd "$(dirname "$0")/.."

KEY="${CIQ_KEY:-$HOME/.Garmin/ConnectIQ/keys/developer_key.der}"
OUT="${CIQ_OUT:-bin/ftms-garmin-datafield.iq}"

if ! command -v monkeyc >/dev/null 2>&1; then
  echo "error: monkeyc not on PATH — install the Connect IQ SDK first" >&2
  exit 1
fi
if [ ! -f "$KEY" ]; then
  echo "error: developer key not found at $KEY (set CIQ_KEY)" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"
echo "Building $OUT with key $KEY ..."
monkeyc -e -r -w -f monkey.jungle -o "$OUT" -y "$KEY"
ls -la "$OUT"
if command -v sha256sum >/dev/null 2>&1; then sha256sum "$OUT"; fi
echo "OK — store package ready: $OUT"
