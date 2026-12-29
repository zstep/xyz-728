#!/usr/bin/env bash
# Build a checked, unsigned OpenHarmony sideload HAP on the Linux runner.
# The HAP carries the Flutter app and its native assets only; the local runtime
# (Node/Linux guest, libdsh_host) is no longer packaged.
set -euo pipefail

AOT="$(realpath "${1:?Pass the extracted ohos-aot directory}")"
HAP="$(realpath -m "${2:?Pass the output HAP path}")"
: "${OHOS_SDK:?Set OHOS_SDK to the OpenHarmony API 26 SDK directory}"
: "${DSH_OHOS_NATIVE_LIBS:?Set DSH_OHOS_NATIVE_LIBS to the prepared arm64-v8a libraries}"

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$REPO"

WORK="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/dsh-go-ohos.XXXXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

bash tooling/ohos/check-arkts.sh --sdk "$OHOS_SDK" --work "$WORK/arkts" --full --hms-stubs \
  --aot "$AOT" --native "$DSH_OHOS_NATIVE_LIBS"

cp -- "$WORK"/arkts/check-*/app/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap "$HAP"
