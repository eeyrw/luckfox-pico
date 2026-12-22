# Linux 5.10.160 project patch series

Patches are applied in filename order against `sysdrv/source/kernel`.

当前 series（按文件名顺序应用）：

- `0001-uvc-gadget-track-queued-usb-requests.patch`
- `0002-preempt-rt-5.10.180-rt89-rockchip.patch`
- `0003-arm32-rv1106-preempt-rt-fixes.patch`
- `0004-dwc3-gadget-fix-endpoint-teardown.patch`

`0004` 来自 Luckfox issue #296 官方工程师的 `dwc3_gadget_fix.patch`，修复
RV1103/RV1106 DWC3 在 UVC 停止/复合 gadget 热切换时 EP0/EP1 dequeue、stall 与
ENDTRANSFER 路径可能卡死控制器的问题。非 RT 内核 `#9` 实测 10 次 gadget
`uvc-ncm-adb <-> ncm-adb` 切换、5 次应用推流/停止、4 次推流中 `kill -9` 后切回
`ncm-adb`，均未再出现 `UVC disconnect failed with -110`、`ffs_func_unbind` oops 或
USB/ADB 丢失。

PREEMPT_RT 的配置、板端验证与回退方法见 `docs/preempt-rt.md`。
