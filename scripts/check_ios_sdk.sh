#!/bin/bash
set -euo pipefail
sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
major="${sdk%%.*}"
if [[ ! "$major" =~ ^[0-9]+$ ]] || (( major < 27 )); then
  echo "VoxTranslate needs the iOS 27+ SDK for ScreenCaptureKit (found $sdk). Deployment target is iOS 26.0." >&2
  exit 1
fi
