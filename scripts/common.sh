#!/usr/bin/env bash
# Shared configuration for the FYSETC CM68 Host BOX Talos image build.
# shellcheck shell=bash
#
# Pinned generation (DTS provenance: see dts/README.md):
#   Talos v1.15.0 + Linux 7.3.10 + siderolabs/pkgs v1.15.0-11-g5d965ca
# Every value can be overridden from the environment.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$ROOT/work}"
DL="$WORK/downloads"
OUT="${OUT:-$ROOT/dist}"
SRC="${SRC:-$WORK/kernel-src}"

TALOS_VERSION="${TALOS_VERSION:-v1.15.0}"
PKGS_REF="${PKGS_REF:-v1.15.0-11-g5d965ca}"
LINUX_VERSION="${LINUX_VERSION:-7.3.10}"
LINUX_SHA256="${LINUX_SHA256:-42d0e97a7573f377b98f372b69a71c4e7551c9694937917134f076d4961030a1}"
LINUX_MAJOR="${LINUX_VERSION%%.*}"
LINUX_URL="https://cdn.kernel.org/pub/linux/kernel/v${LINUX_MAJOR}.x/linux-${LINUX_VERSION}.tar.xz"
PKGS_RAW="https://raw.githubusercontent.com/siderolabs/pkgs/${PKGS_REF}"

TALOS_RELEASE="https://github.com/siderolabs/talos/releases/download/${TALOS_VERSION}"
TALOS_METAL_RAW="metal-arm64.raw.zst"
TALOS_INITRAMFS="initramfs-arm64.xz"
IMAGER_IMAGE="${IMAGER_IMAGE:-ghcr.io/siderolabs/imager:${TALOS_VERSION}}"

# Sidero kernel patches pinned by pkgs ${PKGS_REF} (verified via API listing).
KERNEL_PATCHES=(
  0001-net-macb-flush-PCIe-posted-write-after-TSTART-doorbe.patch
  0002-net-macb-insert-PCIe-read-barrier-before-TX-completi.patch
  0003-net-macb-add-TX-stall-watchdog-to-recover-from-lost-.patch
  0017-security-lockdown-lock-down-the-kernel-in-EFI-Secure-.patch
  0020-soc-tegra-fuse-read-the-platform-from-HIDREV-on-TF-A.patch
  0021-arm64-cpufeature-Add-ARM64_CPUCAP_SOC_ERRATUM-for-So.patch
  0022-arm64-errata-Add-NXP-i.MX8QM-8QP-workaround-for-A53-.patch
)

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing required tool: $1"; }
