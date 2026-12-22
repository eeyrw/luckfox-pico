# project/patches

集中维护项目 own/第三方构建 patch。原则：**能用新版本或标准配置解决的，不打 patch；
只为当前工具链/硬件/产品确需的必要行为保留最小 patch。**

```text
patches/
├── linux/5.10.160/               # kernel 项目 patch（板级 kernel_src 工作树，-p1）
├── uboot/2017.09/                # U-Boot 项目 patch（当前无 delta）
├── buildroot/<pkg>/<ver>/        # Buildroot 全局 patch（BR2_GLOBAL_PATCH_DIR）
├── media/alsa-lib/1.1.5/         # ALSA 源码重建 fallback（当前默认用 prebuilt）
└── packages/android-tools/4.2.2/ # sysdrv 板级工具包 patch（仅 adbd）
```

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

已移除（不再需要）：

- `buildroot/busybox/1.37.0/0100-busybox-support-chinese-display-in-terminal.patch`：
  改用标准 Buildroot BusyBox 配置 `CONFIG_UNICODE_SUPPORT=y` + `CONFIG_UNICODE_WIDE_WCHARS=y` +
  `CONFIG_LAST_SUPPORTED_WCHAR=0`，不再给 BusyBox 打中文显示 patch。
- `buildroot/busybox/1.37.0/0101-halt-Support-rebooting-with-arg.patch`：
  `reboot loader` 改用独立的 `rk-reboot`（Linux RESTART2 syscall），不修改标准 BusyBox。
  `project/app/uvc_app_tiny/uvc_app/RkLunch.sh` 也改为调用 `rk-reboot loader`。

### Kernel

- `linux/5.10.160/0001-uvc-gadget-track-queued-usb-requests.patch`：跟踪 UVC gadget USB
  request 是否真正入队，STREAMOFF 时只 dequeue 已入队 request，修复控制端点超时和
  `dwc3 ... was not queued` 刷屏；vendor kernel 5.10.160 中不存在该修复，必须保留。

### sysdrv 板级工具（packages）

`android-tools/4.2.2`（仅构建 adbd）：

| Patch | 原因 |
| --- | --- |
| `0001-Fix-makefiles-for-out-of-tree-build.patch` | adbd 在独立 `out/` 目录用 `adbd.mk` 构建所需 VPATH/路径 |
| `0002-Fix-adbd-for-non-Ubuntu-systems.patch` | 去掉 Ubuntu glib/Unity/dbus/sudo 依赖，改用直接 `/bin/sh` |
| `0003-Fix-build-issue-with-uclibc.patch` | uClibc 无 `__b64_pton`，改标准 `b64_pton` |
| `0005-fix-static-link-zlib.patch` | 静态 adbd 链接顺序：`-lcrypto` 在 `-lz` 前，避免 zlib 符号未定义 |
| `0009-fix-adb-can-t-ctrl-c.patch` | `adb shell` 交互 SIGINT 处理 |
| `0011-package-android-tools-fix-adb-forward-bug.patch` | `adb forward` 使用 abstract socket namespace 的兼容修复（RKNN toolkit 需要） |
| `0014-Specify-login-shell-in-standard-way.patch` | 使 `adb shell` 以 `/bin/sh -l` 启动，兼容 BusyBox ash/dash |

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

### ALSA 与 media

`media/alsa-lib` 现状：

- SDK 自带预编译库 `alsa-lib-1.1.5-*.tar.bz2`（arm uclibc/glibc、aarch64）；`media/cfg/cfg.mk`
  中 `CONFIG_ALSA_LIB ?= n`，当前所有 target 都未启用，正常 `media` 构建不会从源码编译
  ALSA，也不会应用 ALSA patch。
- `CONFIG_ALSA_LIB=y` 时 Makefile 优先解压预编译 tarball；只有预编译包不存在时才进入
  `alsa-lib-1.1.5.tar.bz2` 源码路径并应用 `project/patches/media/alsa-lib/1.1.5/`。

历史 ALSA patch 的行为分析：

| 原 patch | 实际作用 | 处理 |
| --- | --- | --- |
| `0001-no-mmu.patch` | 无 MMU 平台把 `fork()` 换成 `vfork()` 并探测 `fork` | 已删除，ARM Linux/uClibc 有 MMU + fork |
| `0002-dlmisc.patch` | FLAT 工具链缺 `dlfcn.h` 时提供空 RTLD 定义 | 已删除，uClibc 有动态加载/dlopen |
| `0003-conditional-enabling-of-libdl-in-m4.patch` | 无 dlopen 平台在 `alsa.m4` 中条件去掉 `-ldl` | 已删除，当前平台有 libdl |
| `0004-add-dcbfilter-16bit-process.patch` | 给 `snd_pcm_readi()` 加 16-bit 直流阻断滤波器（6 声道状态机）；代码在 `#ifdef DCB_FILTER_16BIT` 下，默认被注释掉，只有编译时手动定义才生效 | 已删除；这是非标准 vendor 音频效果，若未来需要应在应用/DSP 层实现，不修改 libasound |
| `0005-add-gain-for-audio-input.patch` | 在每次 `snd_pcm_readi()` 末尾调用 `add_gain()`：读环境变量 `ALSA_LIB_ADD_GAIN`，把除最后两路外的每个 16-bit 样本左移 `level` 位（隐藏的采集增益）；预编译 `libasound.so` 中仍可见 `ALSA_LIB_ADD_GAIN` 字符串，环境未设置时无效果 | 已从源码 patch 删除；未来重新生成预编译库时使用标准 ALSA，不在库内保留隐藏环境变量 hack |
| `0006-alsa-lib-fix-the-overflow-if-DCB_FILTER_16BIT-is-def.patch` | 把 DCB 滤波器的 `a1_y_prev` 从 `int16_t` 改为 `int32_t`，修复启用 DCB 时溢出 | 随 0004 一起删除 |
| `0007-pcm-Fix-two-bugs-in-snd_pcm_area_silence.patch` | 上游修复：补静音 64-bit 批量处理后指针未推进到尾部；24-bit 样本只处理第一帧未循环；该 bug 会留下 PBS 数据或噪声 | 保留（仅源码 fallback；若升级 ALSA 到新版本可直接删除） |

`libv4l/1.16.5`（12 个 patch）和 `argp/1.3`（3 个 patch）已删除：它们只在删除预编译
tarball 后从源码重建时可达，正常构建始终用仓库预编译库（且 `CONFIG_LIBV4L ?= n`）。
media Makefile 中对应 patch 复制逻辑已移除；`libv4l` 源码 fallback 现在使用标准上游源码。

详细音频栈现状与后续建议见 [docs/audio-notes.md](../../docs/audio-notes.md)。

### 其他

- `sysdrv/tools/pc/toolkits/lz4-src/0001-Fix-potential-memory-corruption-with-negative-memmov.patch`：
  bundled lz4 1.9.3 的安全修复（负长度 memmove）；仅在 `erofs-utils` 源码目录存在、
  从源码重建时应用，正常构建用预编译 `mkfs.erofs`。保留，后续升级 lz4 源码版本后可删。
- 所有项目自有 kernel/U-Boot 源码 delta 仍统一在 `project/patches/{linux,uboot}/`。

## 约定

- kernel/U-Boot 构建由 `project/scripts/sync-patched-source.sh` 从干净 vendor
  基线在板级工作区创建硬链接源码树并应用 patch，不直接修改 `sysdrv/source`；
- patch 默认按文件名排序，存在 `series` 时按 `series` 顺序应用；
- 实际应用列表及 SHA-256 记录到
  `output/boards/<board-id>/build/work/sysdrv/{kernel,uboot}_patches.list`；
- 验证前如 vendor 树有解包/旧构建残留，先清理未跟踪文件（例如
  `git clean -fdx sysdrv/source/uboot`）。
