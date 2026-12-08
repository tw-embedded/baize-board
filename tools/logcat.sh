#!/bin/bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
IMG="$SCRIPT_DIR/../android.rootfs"
OUTDIR="$SCRIPT_DIR/../_cache/log"

if [[ ! -f "$IMG" ]]; then
  echo "ERROR: Image not found: $IMG" >&2
  exit 1
fi

sudo -v
loopdev=$(sudo losetup --find --show --read-only --partscan "$IMG")
tmpdir=
cleanup() {
  local status=$?
  if [[ -n "$tmpdir" ]]; then
    sudo rm -rf -- "$tmpdir" || status=$?
  fi
  sudo losetup -d "$loopdev" || status=$?
  return "$status"
}
trap cleanup EXIT
echo "Loop device: $loopdev (read-only)"

PART="${loopdev}p3"
for ((attempt = 0; attempt < 10; attempt++)); do
  [[ -b "$PART" ]] && break
  sleep 0.2
done
if [[ ! -b "$PART" ]]; then
  echo "ERROR: Data partition not found: $PART" >&2
  exit 1
fi

# debugfs can return zero even when it cannot read the filesystem.
stats=$(sudo debugfs -R stats "$PART")
if ! grep -q 'Filesystem magic number:.*0xEF53' <<< "$stats"; then
  echo "ERROR: Cannot read an ext4 filesystem on $PART." >&2
  exit 1
fi

tmpdir=$(mktemp -d)
for path in misc/logd anr system/dropbox tombstones; do
  echo "=== Reading /data/$path ==="
  listing=$(sudo debugfs -R "ls -p /$path" "$PART")
  if ! grep -q '^/[0-9]' <<< "$listing"; then
    echo "WARNING: /data/$path is missing or unreadable." >&2
    continue
  fi
  sudo debugfs -R "rdump /$path \"$tmpdir\"" "$PART"
done

files=$(sudo find "$tmpdir" -type f -size +0c -print)
if [[ -z "$files" ]]; then
  echo "ERROR: No non-empty log files could be extracted from $IMG." >&2
  echo "Check the errors above. Updating the Android image formats /data;" >&2
  echo "otherwise check Android boot progress and init.svc.log_persistent." >&2
  echo "Existing logs in $OUTDIR have not been removed." >&2
  exit 1
fi

sudo chown -R "${SUDO_UID:-$UID}:${SUDO_GID:-$(id -g)}" "$tmpdir"
mkdir -p "$OUTDIR"
cp -a "$tmpdir/." "$OUTDIR/"

echo ""
echo "=== Extracted logs to $OUTDIR (existing logs preserved) ==="
find "$tmpdir" -type f -size +0c -printf '%P (%s bytes)\n'
if ! find "$tmpdir/logd" -type f -name 'logcat*' -size +0c -print -quit 2>/dev/null | grep -q .; then
  echo "WARNING: Other diagnostic files were extracted, but no non-empty logcat files." >&2
  echo "In Android, check: getprop init.svc.log_persistent" >&2
fi
