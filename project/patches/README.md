# project/patches

集中维护第三方与项目自有构建 patch：

```text
patches/
├── linux/5.10.160/         # kernel 项目 patch（基于 sysdrv/source/kernel 基线，-p1）
├── uboot/2017.09/          # U-Boot 项目 patch（基于 sysdrv/source/uboot/u-boot 基线，-p1）
├── buildroot/<pkg>/<ver>/  # Buildroot 全局 patch（BR2_GLOBAL_PATCH_DIR）
├── media/<pkg>/<ver>/      # media 第三方包 patch
└── packages/<pkg>/<ver>/   # sysdrv 板级包/工具 patch
```

当前内容：

- `linux/5.10.160/0001-uvc-gadget-track-queued-usb-requests.patch`：UVC gadget
  请求队列状态跟踪，避免在 stream teardown 时 dequeue 未入队的请求。
- `uboot/2017.09/`：当前无项目自有源码修改；Luckfox U-Boot 板级 DTS/defconfig/
  fragment 均在 `project/boards/`，通过构建参数外置传入。
- `buildroot/`：Buildroot 包/工具全局 patch。
- `media/`：alsa-lib、libv4l、argp 第三方包 patch。
- `packages/`：android-tools、eudev、kmod、util-linux、openssl、busybox 板级包 patch。

约定：

- kernel/U-Boot 构建由 `project/scripts/sync-patched-source.sh` 从干净 vendor
  基线在板级工作区创建硬链接源码树并应用 patch，不直接修改 `sysdrv/source`；
- patch 默认按文件名排序，存在 `series` 时按 `series` 顺序应用；
- 实际应用列表及 SHA-256 记录到
  `output/boards/<board-id>/work/sysdrv/{kernel,uboot}_patches.list`；
- 验证前如 vendor 树有解包/旧构建残留，先清理未跟踪文件（例如
  `git clean -fdx sysdrv/source/uboot`）。
