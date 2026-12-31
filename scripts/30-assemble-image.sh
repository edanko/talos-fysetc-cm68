#!/usr/bin/env bash
# Assemble the flashable FYSETC CM68 Talos image.
#
#   * GPT layout based on official Talos v1.15.0 metal-arm64 (EFI 2101 MiB +
#     META 1 MiB), like the Q6A build, with the ESP shifted to LBA 20480
#     (10 MiB) and META moved to follow it so U-Boot fits; both primary and
#     backup GPTs plus the partition-array CRC are updated together.
#   * U-Boot (u-boot-rockchip.bin, Armbian-proven binary by default) written
#     at sector 64 (32 KiB) — the RK3568 SPL search offset; the sbc-rockchip
#     overlay installers do exactly this (off = 512*64).
#   * ESP: stock systemd-boot (BOOTAA64.efi) + plain loader entries pointing
#     at our vmlinuz + extension-augmented initramfs.xz + explicit DTB.
#     No UKI (UKI assumes firmware-supplied DTB; CM68 has no UEFI firmware,
#     U-Boot hands off via bootflow/EFI, and an explicit devicetree is the
#     reliable path — same conclusion as the Q6A port).
#   * initramfs: harvested from an imager-built UKI with our extension baked
#     in (scripts/50 does the full flow; this script accepts either a plain
#     Talos initramfs (INITRAMFS=...) or the harvested one).
set -euo pipefail
source "$(dirname "$0")/common.sh"

need curl; need zstd; need python3; need mcopy; need mdel; need mmd

VMLINUZ="$SRC/arch/arm64/boot/vmlinuz.efi"
DTB="$SRC/arch/arm64/boot/dts/rockchip/rk3568-fysetc-cm68.dtb"
[ -f "$VMLINUZ" ] || die "missing $VMLINUZ (run 10-build-kernel.sh)"
[ -f "$DTB" ]     || die "missing $DTB (run 10-build-kernel.sh)"
UBOOT="${UBOOT_BIN:-$WORK/uboot/u-boot-rockchip.bin}"
[ -f "$UBOOT" ] || die "missing U-Boot binary $UBOOT (see scripts/20-build-uboot.sh)"

mkdir -p "$DL" "$WORK/image" "$OUT"

log "fetching official Talos ${TALOS_VERSION} assets"
[ -f "$DL/${TALOS_VERSION}-$TALOS_METAL_RAW" ] || curl -fL --retry 3 -o "$DL/${TALOS_VERSION}-$TALOS_METAL_RAW" \
  "$TALOS_RELEASE/$TALOS_METAL_RAW"
[ -f "$DL/${TALOS_VERSION}-$TALOS_INITRAMFS" ] || curl -fL --retry 3 -o "$DL/${TALOS_VERSION}-$TALOS_INITRAMFS" \
  "$TALOS_RELEASE/$TALOS_INITRAMFS"

INITRAMFS="${INITRAMFS:-$WORK/extension-stage/initramfs-with-ext.xz}"
if [ ! -f "$INITRAMFS" ]; then
  log "no extension initramfs found; falling back to stock Talos initramfs (GPU/CAN/WiFi modules absent)"
  INITRAMFS="$DL/${TALOS_VERSION}-$TALOS_INITRAMFS"
fi

BASE="$WORK/image/base-metal-arm64.raw"
log "decompressing official Talos disk image"
zstd -d -f -q "$DL/${TALOS_VERSION}-$TALOS_METAL_RAW" -o "$BASE"

RAW="$WORK/image/metal-arm64-fysetc-cm68.raw"
cp -f "$BASE" "$RAW"

log "writing U-Boot at sector 64 (32 KiB)"
python3 - "$RAW" "$UBOOT" <<'PY'
import sys
img, uboot = sys.argv[1], sys.argv[2]
data = open(uboot, 'rb').read()
with open(img, 'r+b') as f:
    f.seek(512 * 64)
    f.write(data)
print(f"wrote {len(data)} bytes of U-Boot at 32768")
PY

log "shifting GPT: ESP to 10 MiB and META after it (overlay PartitionOptions.Offset=2048*10): U-Boot blob is 9.39 MB, stock 1 MiB start would collide"
python3 - "$RAW" <<'PY'
import struct, sys, zlib
path = sys.argv[1]
NEW_FIRST = 2048 * 10  # 10 MiB, matches every sbc-rockchip RK3568 overlay

def parse_header(buf):
    return {
        'raw': bytearray(buf),
        'size': struct.unpack('<I', buf[12:16])[0],
        'backup_lba': struct.unpack('<Q', buf[32:40])[0],
        'last_usable': struct.unpack('<Q', buf[48:56])[0],
        'entries_lba': struct.unpack('<Q', buf[72:80])[0],
        'n': struct.unpack('<I', buf[80:84])[0],
        'esz': struct.unpack('<I', buf[84:88])[0],
    }

def write_header(f, lba, h, first_usable, entries_crc):
    raw = h['raw']
    struct.pack_into('<Q', raw, 40, first_usable)     # FirstUsableLBA
    struct.pack_into('<I', raw, 88, entries_crc)      # PartitionEntryArrayCRC32
    struct.pack_into('<I', raw, 16, 0)
    crc = zlib.crc32(bytes(raw[:h['size']])) & 0xffffffff
    struct.pack_into('<I', raw, 16, crc)              # HeaderCRC32
    f.seek(lba * 512)
    f.write(raw[:h['size']])

with open(path, 'r+b') as f:
    f.seek(512)
    ph = parse_header(f.read(92))
    assert ph['raw'][:8] == b'EFI PART', 'not a GPT disk'
    n, esz = ph['n'], ph['esz']
    f.seek(ph['entries_lba'] * 512)
    entries = bytearray(f.read(n * esz))

    def part(i):
        return struct.unpack_from('<QQ', entries, i * esz + 32)

    def set_part(i, first, last):
        struct.pack_into('<QQ', entries, i * esz + 32, first, last)

    first0, last0 = part(0)
    first1, last1 = part(1)
    size0 = last0 - first0 + 1
    size1 = last1 - first1 + 1
    new_last0 = NEW_FIRST + size0 - 1
    new_first1 = new_last0 + 1      # META follows the shifted ESP
    new_last1 = new_first1 + size1 - 1
    assert new_last1 <= ph['last_usable'], 'shifted partitions exceed usable area'

    # META currently sits where the ESP is moving; preserve its contents.
    f.seek(first1 * 512)
    meta = f.read(size1 * 512)

    set_part(0, NEW_FIRST, new_last0)
    set_part(1, new_first1, new_last1)
    entries_crc = zlib.crc32(bytes(entries)) & 0xffffffff

    # Primary GPT: entries + header.
    f.seek(ph['entries_lba'] * 512)
    f.write(entries)
    write_header(f, 1, ph, NEW_FIRST, entries_crc)

    # Backup GPT: same entries, own header location (kept in sync so tools
    # that fall back to the backup header see the same layout).
    f.seek(ph['backup_lba'] * 512)
    bh = parse_header(f.read(92))
    assert bh['raw'][:8] == b'EFI PART', 'backup GPT header missing'
    f.seek(bh['entries_lba'] * 512)
    f.write(entries)
    write_header(f, ph['backup_lba'], bh, NEW_FIRST, entries_crc)

    # Move META data to its new location.
    f.seek(new_first1 * 512)
    f.write(meta)

    print(f"partition0 (ESP): {first0} -> {NEW_FIRST} (last {last0} -> {new_last0})")
    print(f"partition1 (META): {first1} -> {new_first1} (last {last1} -> {new_last1})")
    print(f"moved META data ({len(meta)} bytes) to {new_first1 * 512}")
PY

log "extracting ESP (from the downloaded stock image: standard sector geometry mtools can write)"
ESP="$WORK/image/esp.img"
python3 - "$BASE" "$ESP" <<'PY'
import struct, sys
img, out = sys.argv[1], sys.argv[2]
f = open(img, 'rb'); f.seek(512); h = f.read(92)
assert h[:8] == b'EFI PART', 'not a GPT disk'
entries_lba, = struct.unpack('<Q', h[72:80])
n, sz = struct.unpack('<II', h[80:88])
f.seek(entries_lba * 512); e = f.read(sz)
first, last = struct.unpack('<QQ', e[32:48])
off, size = first * 512, (last - first + 1) * 512
f.seek(off)
open(out, 'wb').write(f.read(size))
print(f"ESP offset={off} size={size}")
PY

log "installing kernel / initramfs / DTB / boot entries into ESP"
mdel -i "$ESP" ::/EFI/Linux/*.efi 2>/dev/null || true
mcopy -i "$ESP" -o "$VMLINUZ"  ::/vmlinuz
mcopy -i "$ESP" -o "$INITRAMFS" ::/initramfs.zst
mcopy -i "$ESP" -o "$DTB" ::/rk3568-fysetc-cm68.dtb
mmd   -i "$ESP" ::/loader/entries 2>/dev/null || true
for e in "$ROOT"/config/esp/entries/*.conf; do
  mcopy -i "$ESP" -o "$e" "::/loader/entries/$(basename "$e")"
done
mcopy -i "$ESP" -o "$ROOT/config/esp/loader.conf" ::/loader/loader.conf
# systemd-boot fallback entry must exist at the ESP root for U-Boot EFI bootflow
mcopy -i "$ESP" -o "$VMLINUZ" ::/EFI/BOOT/vmlinuz.efi 2>/dev/null || true

log "writing ESP back into the disk image"
python3 - "$RAW" "$ESP" <<'PY'
import struct, sys
img, esp = sys.argv[1], sys.argv[2]
f = open(img, 'r+b'); f.seek(512); h = f.read(92)
entries_lba, = struct.unpack('<Q', h[72:80])
n, sz = struct.unpack('<II', h[80:88])
f.seek(entries_lba * 512); e = f.read(sz)
first, last = struct.unpack('<QQ', e[32:48])
off, size = first * 512, (last - first + 1) * 512
data = open(esp, 'rb').read()
assert len(data) <= size
f.seek(off); f.write(data); f.write(b'\x00' * (size - len(data)))
f.close()
print(f"wrote {len(data)} bytes of ESP at {off}")
PY

log "compressing final image"
zstd -T0 -19 -f -q "$RAW" -o "$OUT/metal-arm64-fysetc-cm68.raw.zst"
cp -f "$RAW" "$OUT/metal-arm64-fysetc-cm68.raw"
( cd "$OUT" && sha256sum metal-arm64-fysetc-cm68.raw metal-arm64-fysetc-cm68.raw.zst | sort -k2 > SHA256SUMS )
log "done:"
ls -la "$OUT"
cat "$OUT/SHA256SUMS"
