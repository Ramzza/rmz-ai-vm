#!/usr/bin/env bash
# Runs the SDK's Android CLI with usage metrics and crash reports disabled.
set -euo pipefail

exec "${ANDROID_HOME:-/opt/android-sdk}/cmdline-tools/latest/bin/android" --no-metrics "$@"
