#!/usr/bin/env bash
# Build the complete FYSETC CM68 Talos image from scratch.
#   ./scripts/build.sh            # kernel + DTB + extension + image
#   SKIP_KERNEL=1 ./scripts/build.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
[ "${SKIP_KERNEL:-0}" = "1" ] || { echo "==> [1/4] kernel + DTB"; "$HERE/10-build-kernel.sh"; }
echo "==> [2/4] U-Boot"; "$HERE/20-build-uboot.sh"
echo "==> [3/4] GPU extension"; "$HERE/40-build-extension.sh"
echo "==> [4/4] image with extension"; "$HERE/50-build-image-with-extension.sh"
echo "==> done"
