# Talos Linux for the FYSETC CM68 Host BOX

A **custom, unsupported build** of [Talos Linux](https://www.talos.dev/) that boots on
the [FYSETC CM68](https://github.com/FYSETC/CM68) core board (RK3568) on its Host BOX
carrier — dual GbE, dual CAN-FD, eMMC, AP6256 WiFi/BT, designed as a Klipper/CNC host.

Talos has no official CM68 support and upstream `siderolabs/sbc-rockchip` has no
overlay for it. This repo adds the board (a vendored, modified fork in
[`upstream-sbc-rockchip/`](upstream-sbc-rockchip/)) and builds a flashable image
from the **Armbian-proven** mainline DTS (vendored in [`dts/`](dts/)) and U-Boot
configuration.

> **Status: experimental.** Kernel, DTB, extension and disk image are built and
> structurally verified (GPT, U-Boot placement, ESP payload hashes, extension
> registration in the initramfs). **Not yet boot-tested on physical CM68 hardware** —
> see [Hardware-test checklist](#hardware-test-checklist). No QEMU `virt` smoke
> boot was performed either.

---

## TL;DR

```sh
zstd -d metal-arm64-fysetc-cm68.raw.zst -o talos-cm68.raw
sudo dd if=talos-cm68.raw of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

The zstd image is attached to the GitHub
[release](https://github.com/edanko/talos-fysetc-cm68/releases) (and produced in
`dist/` by a local build; `dist/` and `work/` are not committed).

Target: microSD (boot) or the 32 GB eMMC. Write to eMMC via an SD boot + Talos
install, or with Rockchip tooling (maskrom) — the image is a raw GPT disk.

Serial console: **UART2, 1500000 8N1** (`ttyS2`, CM68 debug header / `serial2`
in the DT). HDMI also carries the kernel log (VOP2 → HDMI, `console=tty0`).

Rebuild everything:

```sh
./scripts/build.sh        # kernel+DTB, U-Boot, extension, image (first run: full kernel build, ~30 min)
SKIP_KERNEL=1 ./scripts/build.sh   # reuse kernel
```

---

## Deliverables and layout

| File | Description |
| --- | --- |
| `dist/metal-arm64-fysetc-cm68.raw` | Flashable disk image (2.36 GB), build output |
| `dist/metal-arm64-fysetc-cm68.raw.zst` | zstd-compressed image (~254 MB), build output / release asset |
| `dist/SHA256SUMS` | Checksums, build output |
| `upstream-sbc-rockchip/` | Vendored, modified copy of `siderolabs/sbc-rockchip` v0.3.1 with `fysetc-cm68` added (profile, installer, U-Boot pkg). Registration wired in `profiles/pkg.yaml` + `installers/pkg.yaml`. |
| `extension/rk3568-gpu/` | Talos system extension: GPU/CAN/WiFi/BT/touch/audio modules + BRCM firmware |
| `dts/rk3568-fysetc-cm68.dts` | CM68 board devicetree (from the Armbian `rockchip64` patchset; provenance in [`dts/README.md`](dts/README.md)) |
| `config/cm68.config` | Kernel config fragment over Sidero's pinned arm64 config |
| `config/esp/` | systemd-boot loader config shipped in the ESP |
| `patches/kernel/` | Optional local kernel patches, applied after Sidero's (`*.patch`) |
| `scripts/` | Reproducible build pipeline (10 kernel → 20 uboot → 40 extension → 50 imager-harvest → 30 assemble) |

Pinned generation: **Talos v1.15.0 + Linux 7.3.10 + siderolabs/pkgs v1.15.0-11-g5d965ca**
(the CM68 DTS is byte-identical across the Armbian 6.18/7.3/7.4 patchesets).

---

## Building from source

### Host prerequisites

- Linux host (x86_64 tested); the arm64 kernel is cross-compiled with LLVM.
- Build tools: `bash`, `curl`, `tar`, `xz`, `patch`, `make`, `clang`/`llvm`
  (toolchain `LLVM=1`), `pahole`, `bc`, `bison`, `flex`, `openssl`, `perl`,
  `python3`, `cpio`, `kmod` (`depmod`), `binutils` (`ar`), `zstd`,
  `mtools` (`mcopy`, `mdel`, `mmd`), `llvm-objcopy` (from `llvm`).
  Typical package sets: `base-devel clang llvm lld bc pahole bison flex openssl
  perl cpio kmod python3 mtools zstd` (Arch) or the equivalents for any distro.
- Docker, used for the `ghcr.io/siderolabs/imager:v1.15.0` run and the extension
  image build.
- A container registry reachable at `127.0.0.1:5005` for the extension image
  (default `EXT_IMAGE=127.0.0.1:5005/siderolabs/rk3568-gpu:0.4.0`). For example:
  `docker run -d -p 5005:5000 --name talos-registry registry:2`. Override
  `EXT_IMAGE` and/or `PUSH=false` if you use another registry; the imager
  container pulls the extension from the registry.
- Go 1.27 only if you rebuild the overlay installer binaries under
  `upstream-sbc-rockchip/` (not needed for the image pipeline below).

### Inputs you provide

- **U-Boot binary.** The image uses the Armbian-proven binary for this board
  (U-Boot `generic-rk3568_defconfig`, rkbin DDR blob + TF-A BL31). Supply it as
  `UBOOT_SOURCE_DEB=/path/to/linux-u-boot-fysetc-cm68-*.deb` (extracted from the
  Armbian package), `UBOOT_BIN=/path/to/u-boot-rockchip.bin`, or a prebuilt
  `work/uboot/u-boot-rockchip.bin`. The pipeline does not compile U-Boot from
  source.
- **WiFi/BT firmware.** By default the three AP6256 blobs are fetched from the
  linux-firmware git repository. Set `FIRMWARE_DEB=/path/to/armbian-firmware*.deb`
  to extract them from a local Armbian firmware package instead.
- **DTS.** Vendored in `dts/`; override with `CM68_DTS=/path/to/board.dts`.

### Pipeline

1. `scripts/10-build-kernel.sh` — downloads pinned Linux 7.3.10, Sidero's
   config + patch set at `PKGS_REF`, applies `config/cm68.config`, the bundled
   DTS and optional `patches/kernel/*.patch`, verifies the required CM68
   symbols survived `olddefconfig`, and builds `vmlinuz.efi`, modules and the
   DTB.
2. `scripts/20-build-uboot.sh` — stages the U-Boot binary.
3. `scripts/40-build-extension.sh` — selects the module dependency closure from
   the just-built kernel, signs the modules with the kernel build key, copies
   firmware, and builds + pushes the `rk3568-gpu` extension image.
4. `scripts/50-build-image-with-extension.sh` — runs Talos imager with the
   extension, harvests the extension-augmented initramfs from the UKI, and
   calls step 5.
5. `scripts/30-assemble-image.sh` — starts from the official metal-arm64 image,
   writes U-Boot at sector 64 (32 KiB), shifts the ESP to 10 MiB and META right
   after it (updating both GPT copies and CRCs), installs `vmlinuz`,
   `initramfs.zst`, the DTB and the `config/esp/` systemd-boot entries, and
   writes `dist/metal-arm64-fysetc-cm68.raw{,.zst}` + `SHA256SUMS`.

Environment knobs (all optional): `TALOS_VERSION`, `IMAGER_IMAGE`, `PKGS_REF`,
`LINUX_VERSION`, `LINUX_SHA256`, `CM68_DTS`, `UBOOT_BIN`, `UBOOT_SOURCE_DEB`,
`FIRMWARE_DEB`, `EXT_IMAGE`, `PUSH`, `WORK`, `SRC`, `OUT`, `DOCKER_CONFIG`,
`SKIP_KERNEL`. Values are read in `scripts/common.sh`.

To verify a build output:

```sh
(cd dist && sha256sum -c SHA256SUMS)
```

and structurally, with the checks used during development (covered in the
limitations below): GPT primary/backup CRCs and non-overlapping partitions,
U-Boot at offset 32768, ESP payload hashes, and the extension layers inside the
initramfs (`extensions.yaml` metadata plus 22 modules whose vermagic is
`7.3.10-talos`).

---

## How it boots

```
eMMC/SD (GPT)
├─ sector 64 (32 KiB): u-boot-rockchip.bin  (generic-rk3568, rkbin DDR + TF-A BL31)
├─ gap ──────────────── 10 MiB of reserved space (overlay Offset = 2048*10)
├─ EFI (2101 MiB FAT32 @ 10 MiB)
│    EFI/BOOT/BOOTAA64.efi   stock systemd-boot 262 (from Talos metal image)
│    vmlinuz                 custom 7.3.10-talos kernel (EFI stub)
│    initramfs.zst           Talos initramfs + rk3568-gpu extension baked in
│    rk3568-fysetc-cm68.dtb  Armbian mainline DTS, built on 7.3.10
│    loader/entries/talos.conf (+ talos-debug.conf)
└─ META (1 MiB, immediately after EFI; both shifted to clear U-Boot)
```

U-Boot `bootflow scan` finds the ESP, launches systemd-boot, which loads the
kernel + initramfs + **explicit DTB** (`devicetree` key). No UKI: the stock
Talos UKI assumes firmware-supplied DTB; CM68 has no UEFI firmware, so the
plain Type #1 entry (the Dragon Q6A solution) is the reliable path.

Two boot entries ship: `talos` (normal) and `talos-debug` (verbose, HDMI +
serial, `initcall_debug`, `panic=0` — photograph the last line on a hang).

---

## GPU status (read this before assuming acceleration works)

| Block | Hardware | Driver | Status |
| --- | --- | --- | --- |
| **GPU** | Mali-G52 MC2 | `panfrost` (=m, in extension) | ✅ Should work: mainline DT node (`rockchip,rk3568-mali`) + driver present. Expect `/dev/dri/renderD128` once the extension loads. **Untested on hardware.** |
| VPU | RKVDEC/RKVENC | stock =y/m | present in stock Talos config; untested |
| CAN-FD ×2 | RK3568 CAN-FD | `rockchip_canfd` (=m, in extension) | ✅ DT nodes `can1/can2` with mainline compatible; expect `can0/can1` after extension load |
| WiFi/BT | AP6256 (BCM43456) | `brcmfmac` + `hci_uart/btbcm` (=m, in extension) + firmware blobs | ✅ Firmware shipped (`brcmfmac43456-sdio.bin`, `.clm_blob`, `BCM4345C0.hcd` from linux-firmware or a local Armbian firmware deb). NVRAM falls back to generic (no `fysetc,cm68` txt — same as Armbian). Untested. |
| Ethernet ×2 | 2× RGMII GbE | dwmac-rockchip (=y) | should enumerate via DT PHYs |
| Storage | eMMC (sdhci) + microSD (dw-mmc) | (=y) | boot-critical, forced built-in (see below) |

The RK3568 NPU has **no working driver path on mainline 7.3.10**: there is no
NPU node in `rk3568.dtsi` and the Rocket driver only binds
`rockchip,rk3588-rknn-core`, so it cannot probe on CM68.
`CONFIG_DRM_ACCEL_ROCKET=m` is left at the stock Talos value; the module simply
isn't shipped in the `rk3568-gpu` extension.

---

## Kernel config delta (summary)

Stock Talos 1.15.0 config already has most RK3568 platform drivers `=y`
(`ARCH_ROCKCHIP`, pinclock, `MMC_DW_ROCKCHIP`, `DRM_ROCKCHIP`, RK808
regulators, IOMMU, thermal…), but **lacks or demotes** the CM68 essentials.
`config/cm68.config` therefore:

- forces `=y`: `MMC_SDHCI{,_PLTFM,_OF_DWCMSHC}`, `STMMAC_ETH`+`DWMAC_ROCKCHIP`,
  `USB_XHCI_HCD`+`USB_XHCI_PLATFORM`, `USB_EHCI_HCD{,_PLATFORM}` (whole
  tristate chains — forcing a child `=y` under an `=m` parent silently demotes);
- enables `=m`: `DRM_PANFROST`, `CAN_ROCKCHIP_CANFD`,
  `BRCMFMAC{,_SDIO}` behind `WLAN=y`+`WLAN_VENDOR_BROADCOM=y` (both **off** in
  stock Talos — without them the Broadcom menu is invisible),
  `BT_HCIUART_BCM` behind `SERIAL_DEV_BUS=y` (same trap), touch, ADC keys,
  Rockchip I2S/simple-card audio;
- `CONFIG_DRM_LIMA=n` (explicitly *not* the G52 driver).

The build script **fails loudly** if any required symbol doesn't survive
`olddefconfig` — this caught 6 silent demotions during development.

Note: there is no `CONFIG_RESET_ROCKCHIP` in mainline; RK3568 resets come from
the CRU clock driver (`COMMON_CLK_ROCKCHIP=y` in stock).

---

## Overlay (upstream-sbc-rockchip fork)

`upstream-sbc-rockchip/` is a plain vendored copy (no nested `.git`) of
`siderolabs/sbc-rockchip` v0.3.1 (commit `6e578a2`) with the pins bumped to
Talos v1.15.0 (`PKGS=v1.15.0-11-g5d965ca`, `TOOLS=v1.15.0`, Go 1.27, installer
machinery v1.15.0). It adds board `fysetc-cm68` following the odroid-m1/rock3b
RK3568 pattern:

- `profiles/fysetc-cm68/fysetc-cm68.yaml` — metal/arm64, GRUB, 1.3 GB image;
- `installers/fysetc-cm68/` — Go installer: U-Boot at sector 64, DTB →
  `EFI/dtb/…`, kernel args `console=ttyS2,1500000n8 …`, partition offset 10 MiB;
- `artifacts/fysetc-cm68/u-boot/pkg.yaml` — `generic-rk3568_defconfig`
  (Armbian-proven for CM68) + TF-A BL31 + rkbin DDR `rk3568_ddr_1560MHz_v1.23.bin`;
- registered in `profiles/pkg.yaml` and `installers/pkg.yaml` (stages + DTB feed).

Caveat: the DTB feed block pulls `rk3568-fysetc-cm68.dtb` from the official
pkgs kernel image, which doesn't carry this DTS yet — the block is present for
completeness and will work once the DTS lands upstream in `siderolabs/pkgs`.
Until then, imager-built images need the DTB supplied from this build (which
the hand-assembled `dist/` image does). The shipped image in `dist/` does
**not** depend on that feed.

---

## Updating

**`talosctl upgrade` is not supported for this image** — it installs a UKI,
which this U-Boot/systemd-boot + explicit-DTB setup does not use. Update by
rebuilding and replacing the ESP payloads (preserves cluster state in
STATE/EPHEMERAL) or reflashing. See the Q6A project's
[`docs/UPDATE-UPGRADE.md`](https://github.com/trailcurrentoss/TrailCurrentGodwit)
pattern: copy new `vmlinuz`/`initramfs.zst`/DTB into the ESP, reboot.

---

## Hardware-test checklist

On a physical CM68 Host BOX, in order:

1. Flash SD/eMMC, connect serial (UART2 @ 1500000 8N1) + Ethernet + 12 V supply.
2. U-Boot banner → `bootflow` finds ESP → systemd-boot menu → kernel on serial.
3. Talos reaches maintenance mode; note the node IP on serial/HDMI.
4. `talosctl -n <ip> gen config … && apply-config --insecure`.
5. Verify (on node, via `talosctl`/`nsenter` or dashboard):
   - `lsblk` — eMMC (`mmcblk1`?) + SD present;
   - `ip link` — **two** NICs up (dual GbE!);
   - `ls /sys/class/net/can*` / `ip -d link show can0` — CAN-FD nodes after extension load;
   - `ls /dev/dri/` — expect `renderD128` (panfrost GPU);
   - extension active: boot log shows `enabling system extension rk3568-gpu`;
   - WiFi: `dmesg | grep brcmfmac` (AP6256 assoc is optional — Talos prefers wired).
6. If it hangs: boot `talos-debug`, photograph last lines; `initcall_debug`
   names the hanging driver. Known-suspect areas (from Armbian bring-up):
   RTC HYM8563 probe (`-ENXIO` on some carriers — I2C5 pull-ups R1/R9/R3/R11),
   LVDS panel (no mainline RK3568 LVDS — HDMI works, 7" panel does not;
   backlight/touch DT nodes exist independently).

---

## Known limitations

- **No hardware boot test yet.** Everything above "first boot" is build-level
  verification only (hashes, GPT primary/backup CRCs, DTB contents, module
  presence/vermagic).
- **`talosctl upgrade` unsupported** (UKI) — ESP-swap updates only.
- **LVDS panel** unavailable on mainline (HDMI works); **RTC** may not probe
  on all carriers (Armbian-documented).
- **WiFi NVRAM**: generic fallback (no board-specific txt shipped).
- **SecureBoot**: off (overlay profile `secureboot: false`).

## License

The scripts, configs and docs in this repository are MIT-licensed — see
[`LICENSE`](LICENSE). The vendored `upstream-sbc-rockchip/` is MPL-2.0 (see its
[`LICENSE`](upstream-sbc-rockchip/LICENSE)); the board DTS is
`GPL-2.0+ OR MIT` (SPDX header); the kernel config follows Linux's GPL-2.0.
U-Boot and firmware binaries are not stored in the repository (the release
image contains them).

## References

- FYSETC CM68: <https://github.com/FYSETC/CM68> · Host BOX: <https://github.com/FYSETC/CM68-HOST-BOX>
- Armbian board config: `config/boards/fysetc-cm68.conf` in
  <https://github.com/armbian/build> (generic-rk3568 U-Boot, spl-blobs, GPT,
  FAT boot)
- `siderolabs/sbc-rockchip` RK3568 boards: odroid-m1, rock3b, nanopi-r5s
- Dragon Q6A Talos port (community, systemd-boot + explicit DTB + extension
  pattern reused here): <https://github.com/trailcurrentoss/TrailCurrentGodwit>
- Talos support matrix: <https://docs.siderolabs.com/talos/v1.15/getting-started/support-matrix>
