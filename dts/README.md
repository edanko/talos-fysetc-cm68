# CM68 board devicetree

`rk3568-fysetc-cm68.dts` is the FYSETC CM68 (RK3568) core board + Host BOX
carrier devicetree, vendored from the Armbian `rockchip64` kernel patchset.
It is byte-identical in the 6.18/7.3/7.4 patchesets
(SHA-256 `b034f1b78ade42f83dfc5c4553dd5b26cdc88808f030097a390a2df4c50be200`).

The file itself is dual-licensed `GPL-2.0+ OR MIT` (see its SPDX header).

The DTS has not landed in mainline Linux or `siderolabs/pkgs`; the kernel
build copies it into the tree as
`arch/arm64/boot/dts/rockchip/rk3568-fysetc-cm68.dts` and adds the DTB to the
Rockchip Makefile.

Override the source file with `CM68_DTS=/path/to/file.dts` if you have a
newer board revision.
