# project/patches

集中维护项目 own/第三方构建 patch。原则：**能用新版本或标准配置解决的，不打 patch；
只为当前工具链/硬件/产品确需的必要行为保留最小 patch。**

```text
patches/
├── linux/5.10.160/               # 公共 kernel patch（所有方案都应用）
├── uboot/2017.09/                # U-Boot 项目 patch（当前无 delta）
├── buildroot/<pkg>/<ver>/        # Buildroot 全局 patch（BR2_GLOBAL_PATCH_DIR）
└── packages/android-tools/4.2.2/ # legacy sysdrv 静态 adbd 兼容 patch
```

板级 kernel source overlay 位于 `project/boards/<soc>/<board>/linux/overlay/`（例如
Pro Max 的 ST7565 驱动源码），由 BoardConfig/feature 通过
`project_add_kernel_source_overlay` 注册；方案专属 kernel patch 与 kernel source
overlay 位于 `project/solutions/<name>/kernel/{patches,prebuilt}/`（如 UVC 的 `0001`、
RT 的 `0002`/`0003`、fastboot 内置驱动 Kbuild patch + prebuilt `.S`）。构建时先应用
`patches/linux/5.10.160/` 公共 patch，再按 `load_solution` 顺序应用各方案的 patch，
最后复制板级和 solution source overlay 到板级 kernel 工作树。

media/ 不再自带通用库；`alsa-lib`、`libdrm`、`libv4l` 等由 Buildroot package
提供，media 通过 Buildroot staging sysroot 使用它们。详见
[docs/topics/audio.md](../../docs/topics/audio.md) 与 [media/README.md](../../media/README.md)。

## 当前保留的 patch 及理由

### Buildroot（2025.02.21）

当前外部工具链是固定 `arm-rockchip830-linux-uclibcgnueabihf`（GCC 8.3 + uClibc），
以下 patch 是包在该 libc 下编译/链接所必需，不能删：

| Patch | 原因 |
| --- | --- |
| `bluez5_utils/5.79/0001-support-wordexp-on-uclibc.patch` | uClibc 无 `wordexp.h`；`luckfox_pico_w_defconfig` 启用 BlueZ client/tools，需补齐兼容实现 |
| `mpv/0.35.1/0002-change-j1.patch` | uClibc libm 无 `j1()`（实测链接 undefined reference），mpx 的 filter kernel 需要替代实现 |
| `pppd/2.5.5/0001-guard-getauxval-on-uclibc.patch` | uClibc 无 `sys/auxv.h` / `getauxval()` |
| `procps-ng/4.0.5/0001-skip-xlocale-when-unavailable.patch` | uClibc 无 `locale_t`/`newlocale`/`LC_NUMERIC_MASK`，`uptime/sysinfo` 条件编译跳过 |
| `android-tools/4.2.2+git20130218/0018-fix-adb-can-t-ctrl-c.patch` | adbd 启动时重置继承的 SIGINT，恢复 `adb shell` 交互 Ctrl-C（上游 Buildroot 包未包含） |
| `android-tools/4.2.2+git20130218/0019-fix-adb-forward-bug.patch` | Linux 上 abstract unix socket namespace 兼容修复，`adb forward`/`localabstract:` 需要（RKNN toolkit 曾依赖） |
| `android-tools/4.2.2+git20130218/0020-specify-login-shell-in-standard-way.patch` | `adb shell` 以 `/bin/sh -l` 启动并正确传参，保持 BusyBox ash 登录环境与 `/etc/profile` 行为 |

Buildroot 上游 `android-tools` 包已经自带 out-of-tree 构建、非 Ubuntu services、
uclibc `b64_pton`/base64、头文件兼容以及动态链接 OpenSSL/zlib 所需的 patch，
因此 Buildroot 不重复引入原 vendor 的 0001/0002/0003/0005，只保留上述 3 个行为修正；
`project/patches/packages/android-tools/4.2.2/` 只保留 legacy BusyBox/fastboot 静态 adbd
需要的 0001/0002/0003/0005 兼容 patch，并通过 Makefile 复用这里的 0018-0020，
不保存第二份行为 patch 副本。

已移除（不再需要）：

- `buildroot/busybox/1.37.0/0100-busybox-support-chinese-display-in-terminal.patch`：
  改用标准 Buildroot BusyBox 配置 `CONFIG_UNICODE_SUPPORT=y` + `CONFIG_UNICODE_WIDE_WCHARS=y` +
  `CONFIG_LAST_SUPPORTED_WCHAR=0`，不再给 BusyBox 打中文显示 patch。
- `buildroot/busybox/1.37.0/0101-halt-Support-rebooting-with-arg.patch`：
  `reboot loader` 改用独立的 `rk-reboot`（Linux RESTART2 syscall），不修改标准 BusyBox。
  `project/solutions/uvc/app/uvc_app/RkLunch.sh` 也改为调用 `rk-reboot loader`。

### Kernel（公共部分 `project/patches/linux/5.10.160/`）

- `linux/5.10.160/0004-dwc3-gadget-fix-endpoint-teardown.patch`：RV1103/RV1106 DWC3
  endpoint dequeue/stall/ENDTRANSFER 修复，所有 USB 方案共用。
- `linux/5.10.160/0005-dwc3-reset-ep0-on-unresponsive-disconnect.patch`：DWC3 EP0
  断开超时恢复修复，所有 USB 方案共用。
- `linux/5.10.160/0006-drm-add-st7565-dual-panel-driver.patch`：只在 tiny DRM 的
  `Kconfig`/`Makefile` 注册 `CONFIG_DRM_ST7565_DUAL`；驱动源码独立维护在
  `boards/rv1106/luckfox-pico-pro-max/linux/overlay/drivers/gpu/drm/tiny/st7565-dual.c`，
  经 board kernel source overlay 复制进板级工作树，不再塞进 patch。

### Kernel（solution 专属）

- `solutions/uvc/kernel/patches/0001-uvc-gadget-track-queued-usb-requests.patch`：跟踪 UVC gadget USB
  request 是否真正入队，STREAMOFF 时只 dequeue 已入队 request，修复控制端点超时和
  `dwc3 ... was not queued` 刷屏；vendor kernel 5.10.160 中不存在该修复，必须保留。
- `solutions/audio_rt/kernel/patches/0002-preempt-rt-5.10.180-rt89-rockchip.patch`：Orange Pi
  `orangepi-xunlong/linux-orangepi` commit
  `a0ad355f96b28f13720f436a651d45469ed2b583` 的 Rockchip 适配版
  `patch-5.10.180-rt89`（411 文件）；用于在 Pro Max 上启用 PREEMPT_RT。来源/验证见
  [PREEMPT_RT 实时内核](../../docs/topics/preempt-rt.md)。
- `solutions/audio_rt/kernel/patches/0003-arm32-rv1106-preempt-rt-fixes.patch`：RV1106 ARM32 单核
  `CONFIG_SMP=n`/`CONFIG_HOTPLUG_CPU=n` 下 RT 编译所需的两处最小适配：
  `rockchip_system_monitor.c` 未使用 mutex 条件化、`rockchip-cpufreq.c` 的
  `wake_up_if_idle` 仅在 `CONFIG_SMP` 下调用。
- `solutions/fastboot/kernel/patches/0001-drivers-Makefile-add-fastboot-builtin-drivers.patch`：
  在 kernel `drivers/Makefile` 中添加 `obj-$(CONFIG_ROCKCHIP_THUNDER_BOOT) += rockit-ko/ kmpp/`；
  对应预置 `.S` 源码位于 `solutions/fastboot/kernel/prebuilt/drivers/`，通过 kernel source
  overlay 复制进板级工作树，不再修改 vendor kernel 树或链接 `sysdrv/drv_ko`。

### sysdrv 板级工具（packages）

`android-tools/4.2.2`（仅构建 adbd）：

| Patch | 原因 |
| --- | --- |
| `0001-Fix-makefiles-for-out-of-tree-build.patch` | adbd 在独立 `out/` 目录用 `adbd.mk` 构建所需 VPATH/路径 |
| `0002-Fix-adbd-for-non-Ubuntu-systems.patch` | 去掉 Ubuntu glib/Unity/dbus/sudo 依赖，改用直接 `/bin/sh` |
| `0003-Fix-build-issue-with-uclibc.patch` | uClibc 无 `__b64_pton`，改标准 `b64_pton` |
| `0005-fix-static-link-zlib.patch` | 静态 adbd 链接顺序：`-lcrypto` 在 `-lz` 前，避免 zlib 符号未定义 |

上述 3 个 adbd 行为 patch（`buildroot/android-tools/.../0018-0020` 或 legacy 复制后的
`0018-0020` 文件名）为 Buildroot 与 legacy 静态 adbd 共用，原因见上表。

已移除（原因）：

- `0004-Fix-build-issue-with-musl.patch`、`0007-include-cdefs-h-when-needed.patch`：
  musl/非 glibc 兼容项，uClibc 当前编译不需要。
- `0006-fix-big-endian-build.patch`：仅 big-endian 需要，平台为 ARM/aarch64 little-endian。
- `0008-support-reboot-loader.patch`：标准 `android_reboot(RESTART2)` 已可通过
  `syscon-reboot-mode` 进入 loader，且外部 `rk-reboot` 可用。
- `0010-Support-usb3.0-adbd.patch`、`0012-usb_linux_client-Compat-with-old-kernel.patch`：
  RV1106/RV1103 只有 USB2 + Linux 5.10；标准 adbd 描述符已够用。
- `0013-Support-requiring-login-for-adb-shell.patch` + `adb_auth.sh`：脚本从未安装到
  rootfs，功能不生效；已移除。
- `0015-make-adb-tcp-function-default-enbale.patch`：标准 USB adbd 不需要修改 TCP
  默认监听行为。
- `0015-support-rsa-key-authentication.patch`：未被使用的可选环境变量功能，标准
  `adb` 在 `ADBD_NON_ANDROID`/不安全模式下的默认路径不需要。
- `0016-fix-static-link-dl-lll_unlock_wait_private.patch`：当前静态链接不需要额外 `-ldl`。

legacy `busybox/1.27.2`：**0 个 patch**。标准 BusyBox 1.27.2 在 uClibc/GCC 8.3 下直接
编译通过（normal 和 tiny_arm）；中文显示/reboot arg 等 vendor patch 已移除。

已整体移除的板级工具 patch：

- `eudev/3.2.7`（3 个）：GCC 8.3 原生支持 `_Pragma`；Linux 5.10 头文件已有
  `KEY_ALS_TOGGLE`、`BTN_DPAD_UP`，全部为旧编译器/旧内核兼容。
- `kmod/29`（1 个）：`O_CLOEXEC` 早已由 Linux 2.6.23+ 头文件提供。
- `util-linux/2.37.2`（1 个）：GCC 8.3/c99 默认支持 `restrict`，实测无需强制引入
  `c.h`。
- `openssl/1.1.1h`（5 个）：`OPENSSL_NO_MADVISE` 当前 Configure 未启用；ppc64/ppc 补丁
  不适用于 ARM/aarch64；manpage/reproducible 补丁不影响功能，全部移除后 OpenSSL
  1.1.1h 从干净 tarball 完整编译通过。

### 通用库与 media（0 个 media patch）

`media/alsa-lib`、`media/libv4l`、`media/libdrm` 已整体移除：它们都是 Buildroot 应提供
的通用用户态库（当前 Buildroot 2025.02.21 自带 `alsa-lib 1.2.13`、`libdrm 2.124`、
`libv4l 1.28.1`）。media 的 `Makefile.param` 自动指向板级 Buildroot staging sysroot，
组件按需使用其中的头文件/库；不再维护旧 ALSA/libv4l/argp 预编译 tarball 或 patch。
历史 7 个 ALSA vendor patch 的逐项作用（DCB 滤波、隐藏采集增益、silence 修复等）见
[docs/topics/audio.md](../../docs/topics/audio.md)。`project/patches/media` 目录已不存在。

### 其他

- `sysdrv/tools/pc/toolkits/lz4-src/0001-Fix-potential-memory-corruption-with-negative-memmov.patch`：
  bundled lz4 1.9.3 的安全修复（负长度 memmove）；仅在 `erofs-utils` 源码目录存在、
  从源码重建时应用，正常构建用预编译 `mkfs.erofs`。保留，后续升级 lz4 源码版本后可删。
- 所有项目自有 kernel/U-Boot 源码 delta 仍统一在 `project/patches/{linux,uboot}/`。

## 约定

- kernel/U-Boot 构建由 `project/scripts/sync-patched-source.sh` 从干净 vendor
  基线在板级工作区创建硬链接源码树并应用 patch，不直接修改 `sysdrv/source`；
- patch 默认按目录顺序应用：公共 `patches/linux/5.10.160/` 在前，solution
  `solutions/<name>/kernel/patches/` 追加在后；每个目录内按 `series` 或文件名排序；
- 实际应用列表及 SHA-256 记录到
  `output/boards/<board-id>/build/work/sysdrv/{kernel,uboot}_patches.list`；
- 验证前如 vendor 树有解包/旧构建残留，先清理未跟踪文件（例如
  `git clean -fdx sysdrv/source/uboot`）。
