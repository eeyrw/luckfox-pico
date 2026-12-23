# U-Boot project patches

`2017.09/` is the patch series applied on top of the pristine vendor U-Boot in
`sysdrv/source/uboot/u-boot` during the build.

There are currently no project-owned U-Boot source modifications; board DTS,
defconfigs, and config fragments live under `project/boards/` and are passed
to the build externally. Add future U-Boot source changes here as numbered
`*.patch` files relative to the U-Boot source root (`patch -p1`).

The build creates a board-local U-Boot workspace under
`output/boards/<board-id>/build/work/uboot/` and records applied patches in
`output/boards/<board-id>/build/work/sysdrv/uboot_patches.list`.
