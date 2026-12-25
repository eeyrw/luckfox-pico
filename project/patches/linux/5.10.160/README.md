# Linux 5.10.160 公共 kernel patch

本目录包含应用到所有方案的公共 patch，按文件名顺序应用到板级工作树
`output/boards/<board-id>/build/work/kernel_src/`（vendor 树 `sysdrv/source/kernel`
保持不变）。当前公共 series 包括：

- `0004-dwc3-gadget-fix-endpoint-teardown.patch`
- `0005-dwc3-reset-ep0-on-unresponsive-disconnect.patch`
- `0006-drm-add-st7565-dual-panel-driver.patch`：只在 tiny DRM 的
  `Kconfig`/`Makefile` 注册 `CONFIG_DRM_ST7565_DUAL`；双 ST7565 192×64 单色 GLCD
  驱动源码独立维护在
  `project/boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/st7565-dual.c`，
  由 feature `st7565` 通过 kernel source overlay 复制到板级工作树
- `0007-fbcon-do-not-reserve-logo-space-without-logo.patch`：修复没有可用启动
  logo 时 fbcon 仍按 `SHOW_CENTER` 预留顶部 logo 行、导致 192×64 屏幕上半区
  不能显示 console 的问题

方案专属 patch 已移至各自 `project/solutions/<name>/kernel/patches/`：

- UVC：`solutions/uvc/kernel/patches/0001-uvc-gadget-track-queued-usb-requests.patch`
- AudioRT：`solutions/audio_rt/kernel/patches/0002-preempt-rt-5.10.180-rt89-rockchip.patch`、
  `0003-arm32-rv1106-preempt-rt-fixes.patch`
- Fastboot：`solutions/fastboot/kernel/patches/0001-drivers-Makefile-add-fastboot-builtin-drivers.patch`
  （配合 `kernel/prebuilt/` source overlay）

`0004` 来自 Luckfox issue #296 官方工程师的 `dwc3_gadget_fix.patch`，修复
RV1103/RV1106 DWC3 在 UVC 停止/复合 gadget 热切换时 EP0/EP1 dequeue、stall 与
ENDTRANSFER 路径可能卡死控制器的问题。非 RT 内核 `#9` 实测 10 次 gadget
`uvc-ncm-adb <-> ncm-adb` 切换、5 次应用推流/停止、4 次推流中 `kill -9` 后切回
`ncm-adb`，均未再出现 `UVC disconnect failed with -110`、`ffs_func_unbind` oops 或
USB/ADB 丢失。

`0005` 来自 Rockchip `kernel develop-5.10` 的 DWC3 修复：在
`dwc3_gadget_soft_disconnect()` 中先停止活动传输，等待 EP0 回到 SETUP phase，
超时则强制 `dwc3_ep0_reset_state()` 后 halt 控制器；`run_stop` 前后清除/恢复
`GUSB2PHYCFG.SUSPHY/ENBLSLPM` 防止 halt 超时；`pullup` 传播 soft reset 错误；
EP0 队列状态和断连 giveback 修正。非 RT `5.10.160 #10` 实测 H264 1080p
（9 个 640x368 RGN tile）推流中 `kill -9 rk_mpi_uvc` 后切 `ncm-adb`，无 -110、
无 `rx_complete` oops、ADB/UDC 自动恢复；10 次 gadget 切换和 5 次应用启停压力
测试也保持通过。

PREEMPT_RT 的配置、板端验证与回退方法见 `docs/topics/preempt-rt.md`。
