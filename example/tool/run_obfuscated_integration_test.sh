#!/usr/bin/env bash
#
# Copyright (c) 2026-present New Relic Corporation. All rights reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Runs integration_test/session_replay_capture_test.dart on an obfuscated build on an
# Android device or emulator. Flutter only obfuscates release builds, and a release build
# has no VM service for `flutter drive`, so the app runs the tests when it launches and
# this script reads the result from logcat.
#
# Usage: tool/run_obfuscated_integration_test.sh <device-id>
#   NR_PLAIN_BUILD=1      build without obfuscation; the obfuscation check must then fail
#   NR_TARGET_PLATFORM    defaults to android-arm64
#   ADB                   defaults to adb on the PATH
set -euo pipefail
cd "$(dirname "$0")/.."

device=${1:?usage: tool/run_obfuscated_integration_test.sh <device-id>}
adb=${ADB:-adb}
app=com.newrelic.newrelic_mobile_example

obfuscation=(--obfuscate "--split-debug-info=${TMPDIR:-/tmp}/newrelic-sr-symbols")
if [ "${NR_PLAIN_BUILD:-}" = 1 ]; then
  obfuscation=()
fi

flutter build apk --release --target-platform "${NR_TARGET_PLATFORM:-android-arm64}" \
  ${obfuscation[@]+"${obfuscation[@]}"} \
  --dart-define=NR_EXPECT_OBFUSCATED=true \
  -t integration_test/session_replay_capture_test.dart

"$adb" -s "$device" install -r build/app/outputs/flutter-apk/app-release.apk
"$adb" -s "$device" shell am force-stop "$app"
"$adb" -s "$device" logcat -c
"$adb" -s "$device" shell am start -n "$app/.MainActivity" > /dev/null

for _ in $(seq 1 120); do
  log=$("$adb" -s "$device" logcat -d -s flutter)
  if grep -q 'All tests passed!' <<< "$log"; then
    echo "$log"
    exit 0
  fi
  if grep -q 'Some tests failed' <<< "$log"; then
    echo "$log"
    exit 1
  fi
  sleep 1
done
echo "No test result in logcat after 120 s" >&2
exit 1
