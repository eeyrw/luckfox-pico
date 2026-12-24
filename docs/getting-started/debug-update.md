# 在线调试与更新：内核、rootfs 与 Fastboot

> **读前提示**：这篇适合已经有一块能启动的板子、想在不重新整包烧写的情况下快速更新内核/
> rootfs 的读者。第一次编译/烧写请先看 [编译与烧写](build-and-flash.md)。
>
> 先记住安全边界：
> - `boot` 是 raw MTD 分区，可以在线擦写内核（`update-kernel.sh`）；
> - 当前 rootfs 是已挂载的 UBIFS，不能直接 `nandwrite` 整个 rootfs 分区；在线更新用
>   `update-rootfs.sh` 的文件级同步，整包刷写用 Loader + `./rkflash.sh`；
> - 操作前先看下面“结论速览”，不确定时优先走整包烧写或先做备份。

本文针对当前已可启动的板子：

- 板型：RV1106 Luckfox Pico Pro Max，SPI NAND，Buildroot
- 登录：`root` / `luckfox`
- USB 静态 IP：`172.32.0.93`（USB CDC-NCM，标准 USB Ethernet）
- eth0 静态 IP：`192.168.10.93/24`（SBC 调试网口，PC 直连侧可用 `192.168.10.10/24`）
  配置位于 `project/rootfs/overlays/overlay-luckfox-buildroot-init/etc/network/interfaces`
- 内核：`5.10.160`，rootfs：`ubi0:rootfs`（UBIFS，读写）
- SPI NAND：板级 DTS 使用 `rockchip,sfc-no-dma;` + 50MHz，避开 SFC DMA
  timeout 导致 UBIFS 只读/IO 错误（见 `docs/reference/troubleshooting.md` 第 13 节）
- 工具脚本：`project/scripts/debug/update-kernel.sh`、`project/scripts/debug/update-rootfs.sh`
- 首次编译/离线整包烧写见 [编译与烧写](build-and-flash.md)；应用独立部署见
  [应用开发与部署](../customization/applications.md)

## 0. 结论速览（nandwrite / flash_erase 路线）

- 板子里的 **`flash_erase` + `nandwrite -p`** 确实可以直接写 MTD 设备，但它们只适合写
  **未挂载的 raw MTD 分区**；当前 `boot`（`/dev/mtd3`）就是这种分区，所以内核可以
  在线安全更新（`update-kernel.sh` 已实测通过）。
- `rootfs`（`/dev/mtd6`）不是 raw 文件系统，而是 **正在挂载的 UBI/UBIFS**。在正常运行
  的系统里对 `/dev/mtd6` 执行 `flash_erase` / `nandwrite rootfs.img` 会破坏当前根文件
  系统，不能这样做；`update-rootfs.sh` 采用 SSH/rsync 文件级同步到可写 UBIFS（同样
  持久化，且不是 OTA），适合快速调试。
- 如果确实要用 `flash_erase` + `nandwrite` 重写整个 `rootfs.img`，必须从另外的
  recovery/ramdisk 或 Loader/Maskrom 环境执行；当前分区表没有 recovery 分区，整包
  请用主机侧 `./rkflash.sh rootfs`/`./rkflash.sh update`（Loader 模式）烧写。

## 1. 板端存储与可用工具

当前板 `/proc/mtd` 与 `/dev/block/by-name/`：

| MTD | 分区名 | 大小 | 用途/挂载 |
| --- | --- | --- | --- |
| `/dev/mtd0` | `env` | 256K | U-Boot 环境变量/分区表/启动参数 |
| `/dev/mtd1` | `idblock` | 256K | Loader/idblock |
| `/dev/mtd2` | `uboot` | 512K | U-Boot |
| `/dev/mtd3` | `boot` | 4M | 内核 FIT 镜像（`boot.img`，raw MTD） |
| `/dev/mtd4` | `oem` | 30M | UBIFS，`/oem`（驱动、rkipc、媒体库/程序） |
| `/dev/mtd5` | `userdata` | 10M | 当前未挂载 |
| `/dev/mtd6` | `rootfs` | 210M | UBI 设备 `ubi0`，卷 `rootfs`，挂载 `/` |

板端已安装的 MTD/UBI 工具（Buildroot 目标由 Buildroot `mtd` 包安装到
`/usr/sbin/`，legacy 目标仍来自 `sysdrv/tools/board/mtd-utils` 的 `/usr/bin/`）：

- `flash_erase`、`flash_eraseall`（兼容包装，已弃用，建议 `flash_erase /dev/mtdX 0 0`）
- `nandwrite`、`nanddump`、`flashcp`
- `ubiformat`、`ubiattach`、`ubidetach`、`ubimkvol`、`ubirmvol`、`ubirename`、`ubirsvol`、`ubiblock`

**当前未安装**：`ubiupdatevol`、`mtdinfo`、`fw_printenv/fw_setenv`、`rk_ota`。
`rk_ota` 的 Buildroot 包位于 `project/buildroot/package/luckfox-rk-ota/`，当前 BoardConfig
未设置 `RK_ENABLE_OTA=y`；且 `rk_ota` 主要面向带 `misc` + A/B 分区的方案，当前单 rootfs
UBI 布局没有 `_a/_b` 分区，
不能直接用于当前板子的在线 rootfs 更新。

## 2. 快速更新内核（在线写 `boot` 分区）

当前 `boot` 分区是 raw MTD，里面放 FIT 格式的 `boot.img`（FDT header + kernel + DTB/resource），
不挂载文件系统，因此可以在正常系统运行时直接擦除并写入。

### 2.1 推荐方式：`update-kernel.sh`

```bash
# 可选：避免每次输入密码；也可以先 ssh-copy-id 配好公钥
export BOARD_PASSWORD=luckfox

# 仅检查：连接板子、确认 /dev/block/by-name/boot -> mtd3 及镜像大小
./project/scripts/debug/update-kernel.sh --dry-run

# 重新编译内核并在线更新，成功后自动重启
./project/scripts/debug/update-kernel.sh --build --yes --reboot
```

脚本流程：

1. 通过 SSH 检查板端 `boot` 分区路径、MTD 名称、容量和所需工具。
2. 校验本地 `boot.img` 不超过分区大小。
3. 上传到 `/tmp` 并校验 sha256。
4. 默认先通过 `nanddump` 备份当前 `boot` 分区到
   `output/debug-backups/<board-id>-boot-<timestamp>.img`。
5. 执行 `flash_erase -q <boot> 0 0` + `nandwrite -q -p <boot> <image>`。
6. 回读 `nanddump` 并用 sha256 校验写入内容。
7. `--reboot` 时执行 `sync; reboot`。

常用选项：

```bash
./project/scripts/debug/update-kernel.sh --image path/to/boot.img --yes
./project/scripts/debug/update-kernel.sh --no-backup --yes
./project/scripts/debug/update-kernel.sh --host 172.32.0.93 --user root
```

### 2.2 手动等价命令

```bash
scp output/image/boot.img root@172.32.0.93:/tmp/boot.img
ssh root@172.32.0.93 '
  flash_erase -q /dev/block/by-name/boot 0 0
  nandwrite -q -p /dev/block/by-name/boot /tmp/boot.img
  sync
'
```

如需备份当前内核分区：

```bash
ssh root@172.32.0.93 'nanddump -q -f - /dev/block/by-name/boot' > boot-backup.img
```

恢复备份（备份文件是 4M 的完整 boot 分区数据，同样可直接作为 `--image`）：

```bash
./project/scripts/debug/update-kernel.sh --image boot-backup.img --yes
```

### 2.3 注意事项

- 更新内核后如果同时改了内核配置/驱动模块，需要保证 `/oem/usr/ko/` 中的模块与新内核
  vermagic 匹配；先 `./build.sh modules && ./build.sh firmware`，再用 `update-rootfs.sh`
  同步 `/oem`。
- 一定使用 `-p` 的 `nandwrite`（页对齐/坏块跳过），不要用 `dd` 直接写 `/dev/mtdblock3`。
- 写入过程中不要断电；脚本会先备份并回读校验。
- 如果内核写坏导致无法启动，可按住板子 BOOT 键进入 USB 烧写模式，在主机使用
  `./rkflash.sh boot` / `./rkflash.sh update`（或 SocToolKit/upgrade_tool）恢复。
- 不建议随意在线写 `env`、`idblock`、`uboot`；这些分区出错会影响启动链。

## 3. 快速更新 rootfs（文件级在线同步）

当前 rootfs 是挂载在 `/` 的 **可写 UBIFS**（`ubi0:rootfs`），且没有单独的 recovery 分区。
在正常启动状态下，`/dev/mtd6` 已被 UBI 占用且 rootfs 正在运行，**不能**直接对
`/dev/mtd6` 执行 `flash_erase`/`nandwrite`，也不能把 `rootfs.img` 直接写进去：

- `rootfs.img` 是 `ubinize` 生成的 **UBI 镜像**（用于首次烧写/loader 模式整包烧写）；
- `ubiupdatevol` 需要的是 `mkfs.ubifs` 生成的 `.ubifs` 镜像，而且当前 rootfs 卷正在挂载；
- 板上当前也没有安装 `ubiupdatevol`。

因此调试开发最合适的是 **通过 SSH/rsync 把最终 rootfs staging 同步到板端可写 UBIFS**。
同步完成后修改会直接持久化在 flash 的 rootfs 分区中，重启后仍然生效。

### 3.1 `update-rootfs.sh`

先确保已完成最终打包（会生成 `rootfs_<libc>_<chip>` 中的 `S20linkmount`、
应用/媒体 root 文件等；只跑 `./build.sh rootfs` 得到的 staging 还不完整）：

```bash
# 方式 A：脚本自动先打包，再同步并重启
export BOARD_PASSWORD=luckfox
./project/scripts/debug/update-rootfs.sh --build --reboot

# 方式 B：已经 ./build.sh firmware 过，只看差异
./build.sh firmware
./project/scripts/debug/update-rootfs.sh --dry-run
./project/scripts/debug/update-rootfs.sh
./project/scripts/debug/update-rootfs.sh --reboot
```

脚本行为：

- Rootfs 同步：`output/boards/<board-id>/stage/rootfs/ -> board:/`
  - 使用 `rsync -aH --no-times --checksum --delete --numeric-ids --itemize-changes`
  - 只传输内容真正变化的文件（`--checksum`），默认删除宿主 staging 中已不存在的旧文件
  - 排除挂载点/易变运行目录：
    `/dev`、`/proc`、`/sys`、`/tmp`、`/run`、`/oem`、`/userdata`、`/data`、`/usr/local`、
    `/root/.ssh`、`/var/run`、`/var/log`、`/var/lock`、`/var/tmp`、`/var/lib/misc`、
    `/var/lib/seedrng`、`/var/db/dhcpcd`、`/var/empty`、`/etc/random-seed`、`/etc/luckfox.cfg`、
    `/etc/ssh/ssh_host_*`、`/etc/mtab`
- OEM 同步：`output/boards/<board-id>/stage/oem/ -> board:/oem/`
  - 当前板 `RK_BUILD_APP_TO_OEM_PARTITION=y`，`/oem` 是独立 UBIFS，存放驱动模块、rkipc、
    媒体库/样例、IQ 文件等；默认也会同步 `/oem`，并保留板端 `/oem/.*`（如 `.config`、history）。
- `--root-only`：只同步 `/`，不同步 `/oem`。
- `--oem-only`：只同步 `/oem`（例如只更新了 app/media 或驱动模块）。
- `--no-delete`：不删除板端 staging 中没有的文件。
- `--dry-run` / `-n`：只列出会变化的文件，不写板子。
- 同步后建议 `--reboot`（尤其更新了库、init 脚本或驱动模块时）；不重启也可以手工重启对应服务。

可先看当前板端与 staging 的差异（`--dry-run` 输出 `>fc.T...` 表示内容/属性变化）。

### 3.2 手动等价命令（核心部分）

```bash
# rootfs
rsync -aH --no-times --checksum --delete --numeric-ids --itemize-changes \
  --exclude=/dev --exclude=/proc --exclude=/sys --exclude=/tmp --exclude=/run \
  --exclude=/oem --exclude=/userdata --exclude=/data --exclude=/usr/local \
  --exclude=/root/.ssh --exclude=/etc/ssh/ssh_host_* --exclude=/etc/luckfox.cfg \
  --exclude=/etc/mtab --exclude='/var/run' --exclude='/var/log' --exclude='/var/lock' \
  --exclude='/var/tmp' --exclude='/var/lib/misc' --exclude='/var/lib/seedrng' \
  --exclude='/var/db/dhcpcd' --exclude='/var/empty' --exclude='/etc/random-seed' \
  -e ssh output/boards/pro-max-nand-uvc/stage/rootfs/ \
  root@172.32.0.93:/

# OEM
rsync -aH --no-times --checksum --delete --numeric-ids --itemize-changes \
  --exclude='/.*' -e ssh \
  output/boards/pro-max-nand-uvc/stage/oem/ \
  root@172.32.0.93:/oem/
```

> 上面的 rootfs/oem 路径为当前板级 `stage/` 最终组装区；`update-rootfs.sh` 默认自动解析
> `output/boards/<board-id>/stage/{rootfs,oem}`（`output/current` 指向当前板）。

### 3.3 需要整包更新 rootfs 时

如果需要改变分区表、UBI 布局、文件系统格式，或 rootfs 已损坏无法启动：

1. 主机执行 `./build.sh firmware` 生成 `output/image/*.img` 和 `update.img`；
2. 板子进入 loader/maskrom：系统还能登录时执行 `rk-reboot loader` 或
   `./project/scripts/debug/enter-loader.sh --wait`（见第 4 节）；系统无法启动时
   按住 BOOT 键重新上电/连接 USB；
3. 使用现成的 `./rkflash.sh update`（整包）或 `./rkflash.sh rootfs`（单 rootfs）等
   upgrade_tool 流程烧写，或使用 SocToolKit。

后续如需真正的“在线整镜像原子升级”，可再设计 **A/B rootfs UBI 卷**
（`rootfs_a`/`rootfs_b` + U-Boot env 切换 + `ubiupdatevol`），当前布局没有该机制。
`project/scripts/templates/ota_update_nand.sh` 中的 `flash_eraseall + nandwrite` 流程面向
recovery/离线环境，不要在正在运行的 rootfs 上直接对 `/dev/mtd6` 执行。

## 4. 软件进入 Loader（免按 BOOT 键）

板子正常运行且能 SSH/ADB 登录时，不需要按 BOOT 小按钮，可以直接让系统重启进入
**Rockchip Loader / Rockusb 模式**（`upgrade_tool`/SocToolKit 可识别）。

原理：RV1106 的 `rv1106.dtsi` 注册了 `syscon-reboot-mode`（GRF offset `0x20200`，
即物理地址 `0xFF020200`），Linux 通过 `reboot(RESTART2, "loader")` 通知内核
reboot-mode 驱动写入 `0x5242C301`；下次启动时进入 Rockchip USB 下载模式。

> 标准 BusyBox 的 `reboot` applet 不接收模式参数；SDK 使用独立工具 `rk-reboot` 通过
> Linux `RESTART2` syscall 进入指定模式，不再修改 BusyBox。

### 4.1 推荐：`rk-reboot` + `enter-loader.sh`

SDK 已在 `project/buildroot/package/luckfox-toolkits/src/rk-reboot.c`（legacy 路径保留
`sysdrv/tools/board/toolkits/rk-reboot.c`）提供同名小工具（会随 rootfs 安装到
`/usr/bin/rk-reboot`）：

```bash
# 板上执行
rk-reboot                 # 默认 loader
rk-reboot loader          # 进入 Rockchip USB Download / Loader/Maskrom 模式
rk-reboot recovery
rk-reboot normal
```

主机侧还提供了封装脚本：

```bash
export BOARD_PASSWORD=luckfox

# 通过 SSH 触发重启下载模式，并等待 Rockchip USB 设备出现
./project/scripts/debug/enter-loader.sh --wait

# 看到 upgrade_tool ld 输出 DevNo=... Mode=Maskrom/Loader 后再刷写
./rkflash.sh update
```

等价的手动命令：

```bash
ssh root@172.32.0.93 'sync; (rk-reboot loader >/dev/null 2>&1 &)'
# 随后用 upgrade_tool/SocToolKit 查看设备
./tools/linux/Linux_Upgrade_Tool/upgrade_tool ld
```

> 注意用 `(... &)` 让板端 ssh 命令提前返回，否则主机 ssh 可能因 USB 网络突然断开而挂住。

如果板端 rootfs 暂时没有 `rk-reboot`，`enter-loader.sh` 会自动回退到下面两种方式：

```bash
# 方法 A：Python RESTART2 syscall（仅当目标 rootfs 通过 solution fragment 启用 python3）
ssh root@172.32.0.93 "python3 -c 'import ctypes; ctypes.CDLL(None).syscall(88, 0xfee1dead, 0x28121969, 0xa1b2c3d4, b\"loader\")'"

# 方法 B：直接写 GRF OS_REG 后用 BusyBox reboot -f
ssh root@172.32.0.93 'devmem 0xFF020200 32 0x5242C301 && sync && reboot -f'
```

### 4.2 本机实测行为与退出方式

已在当前 Luckfox Pico Pro Max（RV1106）上实测：

- 正常系统读取 `cat /sys/kernel/boot_mode` 为 `normal`，`devmem 0xFF020200 32` 为
  `0x5242C300`。
- 执行 `rk-reboot loader` 后，USB 设备从
  网卡模式变为 `2207:110c`，`upgrade_tool ld` 显示 `DevNo=1 ... Mode=Maskrom`
  （空 SerialNo），即已经进入 USB 下载模式，无需再按 BOOT 键。
- 如果只是测试进入后想回到正常系统而不刷机，直接 `upgrade_tool rd` 可能报
  `Reset Device Fail!`，需要先下载 loader 到 RAM（不写 flash）再复位：

  ```bash
  ./tools/linux/Linux_Upgrade_Tool/upgrade_tool db output/image/download.bin
  ./tools/linux/Linux_Upgrade_Tool/upgrade_tool rd
  ```

  实测执行 `db` 后 `upgrade_tool ld` 显示 `Mode=Maskrom SerialNo=rockchip`，再执行
  `rd` 正常重启回到系统（USB 恢复为 `2207:0019` 网卡设备）。

### 4.3 适用边界

- 这套软件入口依赖系统还能启动并能通过 SSH/ADB 执行命令；如果 U-Boot/内核已损坏
  无法启动，仍需使用硬件 BOOT 键进入 MaskROM 后重新烧写。
- 它进入的是 Rockchip USB 下载（Rockusb）模式，可直接配合 `upgrade_tool` /
  SocToolKit / `./rkflash.sh` 烧写；这与 Android `fastboot` 协议无关（见下一节）。

## 5. `fastboot` 到底是什么？

源码里多处出现 `fastboot`，但它**不是 Android 的 USB `fastboot` 刷机协议**，而是
Rockchip 的 **Thunder Boot（TB）快速启动方案** 在 Luckfox SDK 中的历史命名。

对应关系：

| 名称/配置 | 实际含义 |
| --- | --- |
| `RK_ENABLE_FASTBOOT=y` | fastboot solution 导出的特性标志，供应用侧编译宏使用；通用构建/打包脚本已改为调用 solution 钩子 |
| `*_tb_defconfig`、`solutions/fastboot/kernel/config/*.config` | Thunder Boot 的内核/恢复 fragment |
| `CONFIG_ROCKCHIP_THUNDER_BOOT=y` | 内核 Thunder Boot 支持（含 `THUNDER_BOOT_ISP`、`THUNDER_BOOT_SFC/MMC`） |
| `project/solutions/fastboot/scripts/rv1106-boot-tb.its`、`project/solutions/fastboot/scripts/rv1106-boot-tb-no-ramdisk.its`、`project/solutions/fastboot/scripts/rv1106-boot-tb-ramdisk.its` | Thunder Boot FIT image 配置，支持把 erofs/romfs + ramdisk 与内核一起打包 |
| `project/app/archive/component/fastboot_server` | 板端 **Thunder Boot 服务应用**，用于快速初始化 AIQ/ISP、ROCKIT VI/VENC 等（源码开头注释即 `thunder boot service`），不是 USB fastboot 服务端 |
| `project/app/archive/fastboot_client` | 板端快速启动/低功耗场景示例客户端（相机、RTSP、smart IR、meta），不是 PC 端 fastboot 命令 |
| `RK_UBOOT_RKBIN_MCU_CFG` | MCU 配置名；设置后通用 U-Boot 构建自动生成 rkbin MCU overlay |
| `RK_ENABLE_RAMDISK_PARTITION=y` | 通用 ramdisk 启动能力（rootfs 打进 ramdisk/erofs boot FIT） |

简言之：

- 当前默认 Buildroot 板（`RK_ENABLE_FASTBOOT` 未设置）是**普通启动路径**：
  U-Boot 启动 `boot` 分区 FIT 内核，内核挂载 UBI rootfs；
- 两个 `pro-max-nand-fastboot` / `ultra-emmc-fastboot` target 是 **Thunder Boot 快速启动参考板型**，
  使用 Busybox tiny rootfs、erofs/initramfs 打包、`fastboot_server` 等，和当前板的路由不同；
- 它们的“fastboot”与 `adb fastboot` / `fastboot flash` 无关；SDK 的烧写入口是
  `rkflash.sh` + `upgrade_tool`/SocToolKit（Loader/Maskrom 模式），不是 `fastboot` 协议。
- Fastboot 与 legacy BusyBox 没有必然绑定关系；两个 FASTBOOT target 当前同时选择了
  `LF_TARGET_ROOTFS=busybox` 才触发 legacy `sysdrv/legacy/rootfs.mk`。产品配置和归档条件见
  [板级移植指南](../customization/porting-new-board.md#8-fastboot--thunder-boot-补充) 与
  [sysdrv/ 目录说明](../reference/sysdrv-layout.md#71-legacy-busybox--custom-rootfs-评估结论)。

## 6. 推荐日常调试闭环

```bash
# 1) 改内核 / DTS / 内核配置
./project/scripts/debug/update-kernel.sh --build --yes --reboot

# 2) 改 Buildroot rootfs / 脚本 / media / 驱动模块
./project/scripts/debug/update-rootfs.sh --build --reboot

# 3) 只调 /oem 下内容（先保证 stage/oem 已更新）
./project/scripts/debug/update-rootfs.sh --oem-only --dry-run
./project/scripts/debug/update-rootfs.sh --oem-only --reboot
```

应用调试先按 [应用开发与部署](../customization/applications.md) 用 `app.sh` 构建部署；完整编译/烧写流程和
修改后阶段选择见 [编译与烧写](build-and-flash.md)。

> 建议首次配置好 SSH 公钥（`ssh-copy-id root@172.32.0.93`），或临时使用
> `export BOARD_PASSWORD=luckfox`；脚本本身不保存密码。

---

**文档导航**：[文档首页](../README.md) · [入门指南](README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](../topics/README.md) · [工程历史](../history/README.md)
