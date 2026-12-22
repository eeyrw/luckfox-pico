# Linux kernel project patches

`5.10.160/` contains project-owned patches applied on top of the pristine
vendor kernel in `sysdrv/source/kernel` during the build.

- Patch paths are relative to the kernel source root (`patch -p1`).
- Patches are applied in filename order, or in the order listed in `series`
  when that file exists.
- The build creates a board-local kernel source workspace under
  `output/boards/<board-id>/work/kernel_src/`; the vendor tree stays untouched.
- Applied patch names and SHA-256 digests are recorded in
  `output/boards/<board-id>/work/sysdrv/kernel_patches.list`.

Current patches:

- `0001-uvc-gadget-track-queued-usb-requests.patch`: avoid dequeuing idle USB
  requests during UVC stream teardown.
- `0004-dwc3-gadget-fix-endpoint-teardown.patch`: RV1103/RV1106 DWC3 endpoint
  dequeue/stall/ENDTRANSFER teardown fix (Luckfox issue #296), preventing USB
  controller hangs during UVC stop/gadget hot reconfiguration.
