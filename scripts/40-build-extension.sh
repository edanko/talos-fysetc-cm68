#!/usr/bin/env bash
# Build the rk3568-gpu Talos system extension.
#
# Roots (entry modules) — everything else is pulled in as dependency closure:
#   panfrost (Mali-G52), rockchip-canfd (CAN-FD),
#   brcmfmac (AP6256 WiFi), hci_bcm (AP6256 BT over uart8), goodix (touch),
#   simple-card + rockchip-i2s + rk809 codec (analog audio), gpio-fan.
# Firmware: brcmfmac43456 SDIO blobs + BCM4345C0 BT patchram from
# linux-firmware (fetched on first run into work/firmware-dl).
# Modules are signed with this kernel's own build key (CONFIG_MODULE_SIG_ALL).
set -euo pipefail
source "$(dirname "$0")/common.sh"

need docker; need depmod; need python3; need curl
[ -d "$SRC" ] || die "kernel tree missing; run 10-build-kernel.sh"

EXT_NAME="rk3568-gpu"
EXT_DIR="$ROOT/extension/$EXT_NAME"
KREL=$(cat "$SRC/include/config/kernel.release")
FW_SRC="$WORK/firmware-dl"
ROOTFS="$EXT_DIR/rootfs"
STAGE="$WORK/extension-stage/modules"

ROOT_MODULES=(
  drivers/gpu/drm/panfrost/panfrost.ko
  drivers/net/can/rockchip/rockchip_canfd.ko
  drivers/net/wireless/broadcom/brcm80211/brcmfmac/brcmfmac.ko
  drivers/bluetooth/hci_uart.ko
  drivers/input/touchscreen/goodix_ts.ko
  sound/soc/generic/snd-soc-simple-card.ko
  sound/soc/rockchip/snd-soc-rockchip-i2s.ko
  drivers/input/keyboard/adc-keys.ko
)

SRC_REAL="$(readlink -f "$SRC")"
log "kernel release: $KREL"
log "staging all built modules to compute dependency closure"
rm -rf "$STAGE"
mkdir -p "$STAGE/usr/lib/modules/$KREL"
count=0
while IFS= read -r ko; do
  rel="${ko#"$SRC_REAL"/}"
  install -D -m 0644 "$ko" "$STAGE/usr/lib/modules/$KREL/kernel/$rel"
  count=$((count + 1))
done < <(find "$SRC_REAL" -name '*.ko' -type f)
log "staged $count modules"
[ "$count" -gt 0 ] || die "no kernel modules found under $SRC_REAL; did the kernel build succeed?"
depmod -b "$STAGE/usr" "$KREL"

log "computing closure of root modules"
python3 - "$STAGE/usr/lib/modules/$KREL" "${ROOT_MODULES[@]}" > "$STAGE/closure.txt" <<'PY'
import os, sys
moddir = sys.argv[1]
deps = {}
with open(os.path.join(moddir, "modules.dep")) as f:
    for line in f:
        line = line.strip()
        if not line:
            continue
        target, _, rest = line.partition(":")
        deps[target.removesuffix(".xz")] = [d.removesuffix(".xz") for d in rest.split()]
roots = [os.path.normpath(os.path.join("kernel", r)) for r in sys.argv[2:]]
missing = [r for r in roots if r not in deps]
if missing:
    sys.exit("missing root module(s) in modules.dep: " + ", ".join(missing))
want, seen, stack = [], set(), list(roots)
while stack:
    m = stack.pop()
    if m in seen:
        continue
    seen.add(m)
    if m not in deps:
        continue
    want.append(m)
    stack.extend(deps[m])
for m in sorted(want):
    print(m)
PY
[ -s "$STAGE/closure.txt" ] || die "empty module closure; check ROOT_MODULES paths vs this kernel tree"
log "closure ($(wc -l < "$STAGE/closure.txt") modules):"
sed 's/^/    /' "$STAGE/closure.txt"

log "fetching BRCM blobs (AP6256): optional local firmware deb, then linux-firmware git"
mkdir -p "$FW_SRC/brcm"
# Optional source: an Armbian firmware .deb (FIRMWARE_DEB=...), which ships
# brcmfmac43456-sdio.{bin,clm_blob} + BCM4345C0.hcd. Falls back to fetching
# each blob from the linux-firmware git repository below.
if [ -n "${FIRMWARE_DEB:-}" ]; then
  if [ ! -f "$FIRMWARE_DEB" ]; then
    log "WARNING: FIRMWARE_DEB not found: $FIRMWARE_DEB; will fetch from linux-firmware"
  else
    tmp="$(mktemp -d)"
    if ( cd "$tmp" && ar x "$FIRMWARE_DEB" && tar xf data.tar.xz ./lib/firmware/brcm/brcmfmac43456-sdio.bin ./lib/firmware/brcm/brcmfmac43456-sdio.clm_blob ./lib/firmware/BCM4345C0.hcd 2>/dev/null ); then
      cp "$tmp/lib/firmware/brcm/brcmfmac43456-sdio.bin" "$tmp/lib/firmware/brcm/brcmfmac43456-sdio.clm_blob" "$tmp/lib/firmware/BCM4345C0.hcd" "$FW_SRC/brcm/" && log "firmware from $FIRMWARE_DEB"
    else
      log "WARNING: could not extract blobs from $FIRMWARE_DEB; will fetch from linux-firmware"
    fi
    rm -rf "$tmp"
  fi
fi
for f in brcmfmac43456-sdio.bin brcmfmac43456-sdio.clm_blob BCM4345C0.hcd; do
  dest="$FW_SRC/brcm/$f"
  [ -f "$dest" ] || curl -fsSL -o "$dest" "https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/brcm/$f" || log "WARNING: could not fetch $f"
done
ls -la "$FW_SRC/brcm" || true

log "resetting extension rootfs"
rm -rf "$ROOTFS"
mkdir -p "$ROOTFS/usr/lib/firmware/brcm" "$ROOTFS/usr/lib/modules/$KREL"
[ -d "$FW_SRC/brcm" ] && cp -a "$FW_SRC/brcm/." "$ROOTFS/usr/lib/firmware/brcm/" 2>/dev/null || true

log "copying kernel modules"
while IFS= read -r m; do
  install -D -m 0644 "$STAGE/usr/lib/modules/$KREL/$m" "$ROOTFS/usr/lib/modules/$KREL/$m"
done < "$STAGE/closure.txt"

SIGN_FILE="$SRC/scripts/sign-file"
SIGN_KEY="$SRC/certs/signing_key.pem"
SIGN_X509="$SRC/certs/signing_key.x509"
if [ -x "$SIGN_FILE" ] && [ -f "$SIGN_KEY" ] && [ -f "$SIGN_X509" ]; then
  log "signing modules with the kernel build key"
  while IFS= read -r m; do
    "$SIGN_FILE" sha512 "$SIGN_KEY" "$SIGN_X509" "$ROOTFS/usr/lib/modules/$KREL/$m" 2>/dev/null || true
  done < "$STAGE/closure.txt"
else
  log "WARNING: kernel signing key not found; modules will load unsigned (taint)"
fi

if [ -f "$SRC/modules.builtin" ]; then
  log "installing modules.builtin from our kernel build"
  install -D -m 0644 "$SRC/modules.builtin" "$ROOTFS/usr/lib/modules/$KREL/modules.builtin"
  [ -f "$SRC/modules.builtin.modinfo" ] && \
    install -D -m 0644 "$SRC/modules.builtin.modinfo" "$ROOTFS/usr/lib/modules/$KREL/modules.builtin.modinfo"
fi

depmod -b "$ROOTFS/usr" "$KREL"
log "extension rootfs:"
( cd "$ROOTFS" && find . -type f | sort | sed 's/^/    /' )
du -sh "$ROOTFS"

IMAGE="${EXT_IMAGE:-127.0.0.1:5005/siderolabs/rk3568-gpu:0.4.0}"
log "building extension image $IMAGE"
DOCKER_CONFIG="${DOCKER_CONFIG:-/tmp/docker-anon}" docker build \
  --platform linux/amd64 --tag "$IMAGE" "$EXT_DIR"
if [ "${PUSH:-true}" = "true" ]; then
  log "pushing extension image"
  DOCKER_CONFIG="${DOCKER_CONFIG:-/tmp/docker-anon}" docker push "$IMAGE"
fi
log "extension ready: $IMAGE"
