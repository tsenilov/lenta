#!/bin/bash
set -euo pipefail
app_dir="$1"
if [[ -n "${DEVELOPER_ID_IDENTITY:-}" ]]; then
  codesign --force --deep --options runtime --timestamp --sign "$DEVELOPER_ID_IDENTITY" "$app_dir"
else
  codesign --force --deep --sign - "$app_dir"
fi
codesign --verify --deep --strict "$app_dir"
