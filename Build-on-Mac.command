#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --find swift >/dev/null 2>&1; then
  echo "Установите Xcode или Command Line Tools, затем запустите сборку снова."
  exit 1
fi
bash scripts/build-app.sh
open dist
echo "Готово. Lenta.app находится в папке dist."
