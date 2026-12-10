#!/usr/bin/env bash
# Packages a flashable YARP Recovery installer ZIP for POCO F9 Ultra (songyuan).
set -euo pipefail

DEVICE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
RECOVERY_IMG="${1:?Usage: $0 <recovery.img> <output.zip>}"
OUTPUT_ZIP="${2:?Usage: $0 <recovery.img> <output.zip>}"

if [[ ! -s "$RECOVERY_IMG" ]]; then
    echo "ERROR: recovery.img missing or empty: $RECOVERY_IMG" >&2
    exit 1
fi

magic8="$(xxd -p -l 8 "$RECOVERY_IMG")"
if [[ "$magic8" != "414e44524f494421" ]]; then
    echo "ERROR: Input image does not have ANDROID! header magic: $RECOVERY_IMG" >&2
    exit 1
fi

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/yarp-songyuan-zip.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

stage="${work_dir}/stage"
mkdir -p "${stage}/META-INF/com/google/android"
cp -f "${DEVICE_DIR}/tools/installer/update-binary" "${stage}/META-INF/com/google/android/update-binary"
cp -f "${DEVICE_DIR}/tools/installer/updater-script" "${stage}/META-INF/com/google/android/updater-script"
chmod 0755 "${stage}/META-INF/com/google/android/update-binary"
cp -f "$RECOVERY_IMG" "${stage}/recovery.img"

sh -n "${stage}/META-INF/com/google/android/update-binary"

mkdir -p "$(dirname "$OUTPUT_ZIP")"
rm -f "$OUTPUT_ZIP"
# Fast deflate shrinks trailing AVB zero-padding while keeping flashing fast
(cd "$stage" && zip -r1 "$OUTPUT_ZIP" META-INF recovery.img)
unzip -tq "$OUTPUT_ZIP"
echo "Successfully built flashable installer: ${OUTPUT_ZIP} ($(stat -c '%s' "$OUTPUT_ZIP") bytes)"
