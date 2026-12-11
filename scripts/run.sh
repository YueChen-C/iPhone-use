#!/bin/zsh
# Development runner: build and run without creating an .app bundle. The header shows
# `dev` because there is no bundle version; set IPHONE_USE_VERSION=2.0.2 to preview one.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
exec swift run -c "$CONFIG" iphone-use "$@"
