#!/usr/bin/env bash
# U-Boot for the CM68.
#
# The build uses the Armbian-proven binary for this exact board
# (generic-rk3568_defconfig, rkbin DDR + TF-A BL31). Supply it in one of:
#   1. UBOOT_BIN=/path/to/u-boot-rockchip.bin
#   2. UBOOT_SOURCE_DEB=/path/to/linux-u-boot-fysetc-cm68-*.deb (Armbian
#      package; the binary is extracted from it)
#   3. a prebuilt $WORK/uboot/u-boot-rockchip.bin
set -euo pipefail
source "$(dirname "$0")/common.sh"

UBOOT_BIN="${UBOOT_BIN:-$WORK/uboot/u-boot-rockchip.bin}"
mkdir -p "$(dirname "$UBOOT_BIN")" "$WORK/uboot"

if [ ! -f "$UBOOT_BIN" ] && [ -n "${UBOOT_SOURCE_DEB:-}" ]; then
  [ -f "$UBOOT_SOURCE_DEB" ] || die "UBOOT_SOURCE_DEB not found: $UBOOT_SOURCE_DEB"
  need ar
  log "extracting U-Boot binary from $UBOOT_SOURCE_DEB"
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  ( cd "$tmp" && ar x "$UBOOT_SOURCE_DEB" && tar xf data.tar )
  cp "$tmp/usr/lib/linux-u-boot-edge-fysetc-cm68/u-boot-rockchip.bin" "$UBOOT_BIN"
fi

if [ -f "$UBOOT_BIN" ]; then
  log "U-Boot ready: $UBOOT_BIN ($(stat -c%s "$UBOOT_BIN") bytes)"
  sha256sum "$UBOOT_BIN"
  exit 0
fi

die "no U-Boot binary: set UBOOT_BIN=/path/to/u-boot-rockchip.bin (or UBOOT_SOURCE_DEB=/path/to/linux-u-boot-fysetc-cm68-*.deb), or place it at $UBOOT_BIN; see README.md"
