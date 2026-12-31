#!/usr/bin/env bash
# Build the final CM68 image WITH the rk3568-gpu extension baked into the
# initramfs. Flow (same trick as the Q6A build):
#   1. imager builds a stock metal UKI with our extension appended
#      (imager merges kernel modules + regenerates modules.dep).
#   2. Harvest initramfs.xz out of that UKI (.initrd section).
#   3. 30-assemble-image.sh installs it into our systemd-boot ESP image.
set -euo pipefail
source "$(dirname "$0")/common.sh"

need docker; need zstd; need python3; need llvm-objcopy; need mcopy

EXT_IMAGE="${EXT_IMAGE:-127.0.0.1:5005/siderolabs/rk3568-gpu:0.4.0}"
export DOCKER_CONFIG="${DOCKER_CONFIG:-/tmp/docker-anon}"

mkdir -p "$WORK/extension-stage/out" "$WORK/image"

log "running imager with system extension $EXT_IMAGE"
rm -rf "$WORK/extension-stage/out"
mkdir -p "$WORK/extension-stage/out"
docker run --rm --network host \
  -v "$WORK/extension-stage/out:/out" \
  "$IMAGER_IMAGE" \
  metal --arch arm64 --output /out --insecure \
  --system-extension-image "$EXT_IMAGE"

UKI_ZST="$WORK/extension-stage/out/metal-arm64.raw.zst"
[ -f "$UKI_ZST" ] || die "imager did not produce metal-arm64.raw.zst"
zstd -d -f -q "$UKI_ZST" -o "$WORK/extension-stage/out/metal-arm64.raw"

ESP="$WORK/image/esp-uki.img"
python3 - "$WORK/extension-stage/out/metal-arm64.raw" "$ESP" <<'PY'
import struct, sys
img, out = sys.argv[1], sys.argv[2]
f = open(img, 'rb'); f.seek(512); h = f.read(92)
assert h[:8] == b'EFI PART'
entries_lba, = struct.unpack('<Q', h[72:80])
n, sz = struct.unpack('<II', h[80:88])
f.seek(entries_lba * 512); e = f.read(sz)
first, last = struct.unpack('<QQ', e[32:48])
off, size = first * 512, (last - first + 1) * 512
f.seek(off)
open(out, 'wb').write(f.read(size))
print(f"ESP offset={off} size={size}")
PY

UKI="$WORK/extension-stage/out/talos.efi"
rm -f "$UKI"
mcopy -i "$ESP" "::/EFI/Linux/Talos-${TALOS_VERSION}.efi" "$UKI"

INITRAMFS="$WORK/extension-stage/initramfs-with-ext.xz"
llvm-objcopy --dump-section .initrd="$INITRAMFS" "$UKI"
[ -s "$INITRAMFS" ] || die "failed to extract initramfs from UKI"
log "initramfs with extensions: $(stat -c%s "$INITRAMFS") bytes"

log "assembling final image"
INITRAMFS="$INITRAMFS" "$ROOT/scripts/30-assemble-image.sh"
