#!/usr/bin/env bash
# Build the custom Talos kernel (Linux 7.3.10) with FYSETC CM68 (RK3568)
# support, using Sidero's exact pinned config + patches.
set -euo pipefail
source "$(dirname "$0")/common.sh"

need curl; need tar; need patch; need make; need clang; need pahole; need bc
mkdir -p "$DL" "$SRC" "$DL/patches" "$DL/certs"

log "downloading Linux ${LINUX_VERSION}"
if [ ! -f "$DL/linux-${LINUX_VERSION}.tar.xz" ]; then
  curl -fL --retry 3 -o "$DL/linux-${LINUX_VERSION}.tar.xz" "$LINUX_URL"
fi
echo "${LINUX_SHA256}  $DL/linux-${LINUX_VERSION}.tar.xz" | sha256sum -c -

log "fetching Sidero kernel config + patches (${PKGS_REF})"
curl -fsSL -o "$DL/config-arm64" "$PKGS_RAW/kernel/build/config-arm64"
curl -fsSL -o "$DL/certs/x509.genkey" "$PKGS_RAW/kernel/build/certs/x509.genkey"
for p in "${KERNEL_PATCHES[@]}"; do
  curl -fsSL -o "$DL/patches/$p" "$PKGS_RAW/kernel/build/patches/$p"
done

log "unpacking kernel source (always pristine: patch state must not accumulate)"
rm -rf "$SRC"
mkdir -p "$SRC"
tar -xJf "$DL/linux-${LINUX_VERSION}.tar.xz" -C "$SRC" --strip-components=1

log "merging Sidero config with the CM68 fragment"
cp "$DL/config-arm64" "$SRC/.config"
mkdir -p "$SRC/certs" && cp "$DL/certs/x509.genkey" "$SRC/certs/"
python3 - "$SRC/.config" "$ROOT/config/cm68.config" <<'PY'
import re, sys
cfg, frag = sys.argv[1], sys.argv[2]
overrides = {}
for line in open(frag):
    line = line.strip()
    if not line:
        continue
    # Honor explicit "# CONFIG_X is not set" disables (e.g. Rocket accel).
    m = re.match(r'^# (CONFIG_\w+) is not set$', line)
    if m:
        overrides[m.group(1)] = 'n'
        continue
    if line.startswith('#'):
        continue
    m = re.match(r'^(CONFIG_\w+)=(.*)$', line)
    if m:
        overrides[m.group(1)] = m.group(2)
out = []
for line in open(cfg).read().splitlines():
    m = re.match(r'^(?:CONFIG_(\w+)=|# CONFIG_(\w+) is not set$)', line)
    name = (m.group(1) or m.group(2)) if m else None
    if name and name in overrides:
        continue
    out.append(line)
for k, v in overrides.items():
    out.append(f"# {k} is not set" if v == 'n' else f"{k}={v}")
open(cfg, 'w').write('\n'.join(out) + '\n')
PY

log "installing CM68 board DTS (see dts/README.md for provenance)"
DTS_SRC="${CM68_DTS:-$ROOT/dts/rk3568-fysetc-cm68.dts}"
[ -f "$DTS_SRC" ] || die "missing CM68 DTS: $DTS_SRC"
cp -f "$DTS_SRC" "$SRC/arch/arm64/boot/dts/rockchip/rk3568-fysetc-cm68.dts"
python3 - "$SRC/arch/arm64/boot/dts/rockchip/Makefile" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
if 'rk3568-fysetc-cm68.dtb' not in s:
    s = s.rstrip('\n') + '\ndtb-$(CONFIG_ARCH_ROCKCHIP) += rk3568-fysetc-cm68.dtb\n'
    open(p, 'w').write(s)
PY

apply_patch_idempotent() {
  local patchfile="$1"
  find "$SRC" -name '*.rej' -delete 2>/dev/null || true
  if patch -d "$SRC" -p1 --forward -s --batch < "$patchfile" >"$DL/.patch.log" 2>&1; then
    :
  elif patch -d "$SRC" -p1 -R --dry-run --forward -s --batch < "$patchfile" >/dev/null 2>&1; then
    log "already applied, skipping: $(basename "$patchfile")"
  else
    cat "$DL/.patch.log" >&2 || true
    die "failed to apply $patchfile"
  fi
  find "$SRC" -name '*.rej' -delete 2>/dev/null || true
}

log "applying Sidero kernel patches"
for p in "${KERNEL_PATCHES[@]}"; do
  apply_patch_idempotent "$DL/patches/$p"
done

if compgen -G "$ROOT/patches/kernel/*.patch" > /dev/null; then
  for p in "$ROOT"/patches/kernel/*.patch; do
    log "applying local kernel patch $(basename "$p")"
    apply_patch_idempotent "$p"
  done
fi

log "resolving config (non-interactive)"
make -C "$SRC" ARCH=arm64 LLVM=1 olddefconfig >/dev/null 2>&1

log "verifying CM68 boot-critical options are built-in (=y)"
missing=0
for o in ARCH_ROCKCHIP PINCTRL_ROCKCHIP COMMON_CLK_ROCKCHIP \
         MMC_SDHCI MMC_SDHCI_PLTFM MMC_SDHCI_OF_DWCMSHC MMC_DW_ROCKCHIP MMC_BLOCK \
         STMMAC_ETH DWMAC_ROCKCHIP SERIAL_8250_DW \
         USB_XHCI_HCD USB_XHCI_PLATFORM USB_EHCI_HCD USB_EHCI_HCD_PLATFORM \
         DRM_ROCKCHIP ROCKCHIP_IOMMU RTC_DRV_HYM8563; do
  grep -q "^CONFIG_${o}=y" "$SRC/.config" || { echo "  missing/not-y: CONFIG_${o}"; missing=1; }
done
for o in DRM_PANFROST CAN_ROCKCHIP_CANFD BRCMFMAC; do
  grep -q "^CONFIG_${o}=m" "$SRC/.config" || { echo "  missing/not-m: CONFIG_${o}"; missing=1; }
done
# BT_BCM is promptless (selected by BT_HCIUART_BCM); accept =m or =y.
grep -Eq "^CONFIG_BT_BCM=[my]$" "$SRC/.config" || { echo "  missing: CONFIG_BT_BCM"; missing=1; }
[ "$missing" = 0 ] || die "kernel config is missing required CM68 options (see above); fix config/cm68.config"

log "building kernel (LLVM=1): vmlinuz.efi + modules + CM68 DTB"
make -C "$SRC" -j"$(nproc)" ARCH=arm64 LLVM=1
make -C "$SRC" -j"$(nproc)" ARCH=arm64 LLVM=1 modules
make -C "$SRC" ARCH=arm64 LLVM=1 rockchip/rk3568-fysetc-cm68.dtb

DTB="$SRC/arch/arm64/boot/dts/rockchip/rk3568-fysetc-cm68.dtb"
[ -f "$DTB" ] || die "DTB was not produced"
log "kernel release: $(cat "$SRC/include/config/kernel.release")"
log "DTB: $DTB ($(stat -c%s "$DTB") bytes)"
log "kernel build complete: $SRC/arch/arm64/boot/vmlinuz.efi"
