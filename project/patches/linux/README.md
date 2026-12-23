# Linux kernel project patches

`project/patches/linux/5.10.160/` contains common patches applied to every
solution; solution-specific kernel patches live under
`project/solutions/<name>/kernel/patches/`.

- Patch paths are relative to the kernel source root (`patch -p1`).
- Directories are applied in order: common patches first, then solution patch
  directories in `load_solution` order.
- Within each directory patches are applied in filename order, or in the order
  listed in `series` when that file exists.
- The build creates a board-local kernel source workspace under
  `output/boards/<board-id>/build/work/kernel_src/`; the vendor tree stays untouched.
- Solution kernel source overlays (e.g. `solutions/fastboot/kernel/prebuilt/`) are copied
  into the board-local kernel workspace after patches; the vendor tree is never modified.
- Applied patch paths and SHA-256 digests are recorded in
  `output/boards/<board-id>/build/work/sysdrv/kernel_patches.list`.

Common patches:

- `0004-dwc3-gadget-fix-endpoint-teardown.patch`: RV1103/RV1106 DWC3 endpoint
  dequeue/stall/ENDTRANSFER teardown fix (Luckfox issue #296), preventing USB
  controller hangs during UVC stop/gadget hot reconfiguration.
- `0005-dwc3-reset-ep0-on-unresponsive-disconnect.patch`: backport of Rockchip
  `develop-5.10` DWC3 fixes for unresponsive EP0/SETUP during disconnect
  (`dwc3_ep0_reset_state`, delayed `__dwc3_gadget_stop`, GUSB2PHYCFG SUSPHY/
  ENBLSLPM clear around run/stop, EP0 status/`-ESHUTDOWN` giveback), preventing
  `UVC disconnect failed -110` and stale-request `rx_complete` oops on rebind.

Solution patches:

- `solutions/uvc/kernel/patches/0001-uvc-gadget-track-queued-usb-requests.patch`:
  avoid dequeuing idle USB requests during UVC stream teardown.
- `solutions/audio_rt/kernel/patches/0002-preempt-rt-5.10.180-rt89-rockchip.patch`:
  Rockchip-adapted `patch-5.10.180-rt89` for PREEMPT_RT.
- `solutions/audio_rt/kernel/patches/0003-arm32-rv1106-preempt-rt-fixes.patch`:
  RV1106 ARM32/!SMP RT build fixes.
- `solutions/fastboot/kernel/patches/0001-drivers-Makefile-add-fastboot-builtin-drivers.patch`:
  add fastboot builtin rockit-ko/kmpp Kbuild entries; sources live in the solution's
  `kernel/prebuilt/` source overlay.
