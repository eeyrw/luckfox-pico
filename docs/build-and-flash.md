# 编译与烧写

适用板级：**RV1106 Luckfox Pico Pro Max / SPI NAND / Buildroot**。
各阶段详细输入/输出见 [build-flow.md](build-flow.md)，在线增量更新和免按键进入 Loader
见 [debug-update.md](debug-update.md)。

## 1. 选择板级

```bash
./build.sh lunch
# 直接列出 project/targets/BoardConfig-*.mk 的 16 个短名，例如：
#   [0] 86panel-emmc
#   ...
#   [14] pro-max-nand-uvc
#   [15] pro-max-nand-fastboot
```

选择结果写入根目录 `.BoardConfig.mk` 符号链接；当前默认指向
`project/targets/BoardConfig-pro-max-nand-uvc.mk`。

不修改 `.BoardConfig.mk` 时可临时指定任意 target：

```bash
./build.sh --board BoardConfig-pro-max-nand-uvc.mk <命令>
./build.sh info          # 查看当前配置
```

## 2. 环境检查

```bash
./build.sh check
which arm-rockchip830-linux-uclibcgnueabihf-gcc
arm-rockchip830-linux-uclibcgnueabihf-gcc --version
```

常规 `./build.sh check` 可以检查宿主机依赖；`./build.sh tool` 会先生成/更新板级
配置和输出布局，再把宿主机工具与 `project/scripts`/`sysdrv/tools/pc` 管理的脚本同步到
板级 `build/work/sysdrv/bin/pc/`。

缺少工具按 `check`/`info` 提示安装。工具链不在 PATH 时，根据 `info` 给出的路径进入
`tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/` 执行
`source env_install_toolchain.sh`。板子当前保持外部 uClibc 工具链，不要切换 glibc/musl。

## 3. 编译

### 并行度

默认 `RK_JOBS = CPU 数 - 1`（单核主机为 1），可通过环境变量覆盖：

```bash
RK_JOBS=12 ./build.sh all
RK_JOBS=12 ./build.sh --board BoardConfig-pro-max-nand-uvc.mk media
```

`media` 与 `sysdrv/drv_ko` 由顶层 `make -j"$RK_JOBS"` 创建 GNU Make jobserver，递归
`$(MAKE) -C <component>` 共享同一组 token；组件/子模块 Makefile 内不再各自写死 `-jN`，
因此独立组件可以并行而不会超配 CPU。直接 `make -C media` / `make -C sysdrv drv`
未带 `-j` 时，Makefile 会通过 `RK_MAKE_JOBS_FLAG` 兜底使用 `RK_JOBS`。

### 完整编译

```bash
./build.sh all
./build.sh allsave     # 保留调试包；不带参数运行 ./build.sh 等价于 allsave
```

### 按修改内容重跑必要阶段

通常只重跑相关阶段再 `firmware`，不要每次清空重建：

| 修改内容 | 最短操作 |
| --- | --- |
| Buildroot defconfig / rootfs overlay / solution rootfs hook | `./build.sh rootfs && ./build.sh firmware` |
| 内核 DTS/DTSI 或仅内核镜像调整 | `./build.sh kernel && ./build.sh firmware` |
| 内核 defconfig / kernel fragment / kernel patch（可能影响模块 ABI） | `./build.sh kernel && ./build.sh modules && ./build.sh firmware` |
| 内核模块配置 / `sysdrv/drv_ko` / 模块加载脚本 | `./build.sh modules && ./build.sh firmware`（改了 kernel 时先 `kernel`） |
| U-Boot 配置 / DTS / patch | `./build.sh uboot && ./build.sh firmware` |
| media 库或配置 | `./build.sh media && ./build.sh firmware` |
| 分区表 / BoardConfig | 对应受影响阶段 + `firmware`；必要时 `./build.sh clean all && ./build.sh all` |
| fastboot solution 的 boot/recovery/FIT 钩子 | `./build.sh rootfs && ./build.sh firmware`（recovery 需 `./build.sh recovery`） |
| 只改了 `project/scripts/*` 或 `sysdrv/tools/pc/*/mkfs_*.sh` | 直接重跑对应阶段/`firmware` 即可，`ensure_pc_tools` 会自动同步板级 `pc/` 副本 |
| 单个应用 | 独立构建/部署，不进固件，见 [applications.md](applications.md) |

说明：

- `firmware` 只做镜像组装/打包；打包前校验 `uboot`、`kernel`、`driver`、`rootfs`、
  `media` stage stamp（`RK_ENABLE_RECOVERY=y` 时加 `recovery`）。配置列使用统一的
  板级配置快照摘要，阶段输入列按各自源文件目录计算；配置变化会使已有 stamp 全部失效，
  只改 DTS/U-Boot fragment/overlay 等源文件时则只影响对应阶段的输入摘要。
- `firmware` 打包失败时不会静默继续：stamp 校验失败会一次列出全部失效阶段；`clean`
  会同步删除对应 stamp，避免清理后仍被当作可打包产物。
- `rootfs` 阶段不再隐式编译内核模块；模块由独立的 `modules`（或 `driver`）阶段构建，
  firmware 打包时从 `build/work/sysdrv/kernel_drv_ko` 复制到 OEM。
- 修改 Buildroot overlay 后必须重建 rootfs；只执行 `firmware` 不会重新应用 overlay。
- media stage 目前只跟踪 Makefile/config 输入；如果直接修改 `media/` 下 C 源码/预编译
  资源，请显式执行 `./build.sh media`（`firmware` 不会自动检测这类源码变化）。
- 应用不进入基础固件，也不注册开机自启。
- 清理命令：`./build.sh clean <uboot|kernel|rootfs|driver|sysdrv|media|recovery>`；
  `clean kernel` 同时失效 `kernel`/`driver` stamp 并删除 `kernel_src` 工作树，
  `clean sysdrv` 失效 sysdrv 相关阶段并清理 Buildroot 解压树；`clean all` 会删除
  `.BoardConfig.mk` 和整个 `output/`（破坏性重置）。

## 4. 固件产物

完整编译后位于 `output/boards/<board-id>/image/`（兼容路径 `output/image/`）：

| 文件 | 说明 |
| --- | --- |
| `update.img` | 完整升级固件，推荐烧写 |
| `download.bin` | Loader |
| `uboot.img` / `idblock.img` / `env.img` | U-Boot、idblock、环境变量分区 |
| `boot.img` | 内核 + DTB + resource（FIT） |
| `rootfs.img` | rootfs 分区镜像 |
| `oem.img` | OEM 分区镜像（独立 oem 分区时） |
| `userdata.img` | userdata 分区镜像 |

`./build.sh firmware` 会重新生成并更新这些文件。最终 DTB、`.env.txt`、内核/Buildroot
`.config`、rootfs staging 与镜像内 FIT 的核对命令见
[inspect-build-output.md](inspect-build-output.md)。

## 5. 烧写

烧写脚本为根目录 `rkflash.sh`（指向 `project/rkflash.sh`），默认读取 `output/image/`。

### 5.1 驱动与 udev

```bash
sudo cp tools/linux/Linux_Upgrade_Tool/88-rockusb.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger
```

### 5.2 进入烧写模式

- 系统可正常启动时，使用软件重启进入 Loader：

  ```bash
  # 板端
  rk-reboot loader
  # 或主机通过 SSH 触发并等待
  ./project/scripts/debug/enter-loader.sh --wait
  ```

  详细原理、手动等价命令和退出方式见
  [debug-update.md](debug-update.md#4-软件进入-loader免按-boot-键)。
- 系统无法启动时：连接 USB，按住 BOOT 键重新上电/连接进入 Loader/Maskrom。

确认设备可见：

```bash
lsusb
./tools/linux/Linux_Upgrade_Tool/upgrade_tool ld
```

### 5.3 烧写完整固件（推荐）

```bash
./rkflash.sh update
# 等价于：upgrade_tool uf output/image/update.img
# 不带参数执行 ./rkflash.sh 也等同 update（别名 all）
```

SPI NAND 建议烧写完整 `update.img`，确保 loader、分区表、U-Boot、内核和 rootfs 一致；
烧写完成后设备自动重启。

### 5.4 单独烧写分区

```bash
./rkflash.sh boot      # boot.img 并 reset
./rkflash.sh rootfs
./rkflash.sh oem
./rkflash.sh userdata
./rkflash.sh uboot
./rkflash.sh loader
./rkflash.sh rd
```

修改分区大小或 BoardConfig 后不要只烧单个分区，应重新烧写 `update.img`。
正常系统运行时也可以走在线更新：内核用 `update-kernel.sh`、rootfs/oem 用
`update-rootfs.sh`，见 [debug-update.md](debug-update.md)。
