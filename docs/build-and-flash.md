# 编译与烧写

适用板级：**RV1106 Luckfox Pico Pro Max / SPI NAND / Buildroot**

## 1. 选择板级

```bash
./build.sh lunch
```

依次选择：

```text
硬件版本: RV1106_Luckfox_Pico_Pro_Max  -> 输入 4
启动介质: SPI_NAND                       -> 输入 1
系统版本: Buildroot                      -> 输入 0
```

选择结果保存在 SDK 根目录的符号链接：

```text
.BoardConfig.mk -> project/cfg/BoardConfig_IPC/BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk
```

查看当前配置：

```bash
./build.sh info
```

## 2. 环境检查

```bash
./build.sh check
```

如果缺少串口/打包/设备树工具，根据输出安装对应软件包。

确认交叉工具链可用：

```bash
which arm-rockchip830-linux-uclibcgnueabihf-gcc
arm-rockchip830-linux-uclibcgnueabihf-gcc --version
```

如果找不到，按 `./build.sh info` 中的路径进入：

```text
tools/linux/toolchain/arm-rockchip830-linux-uclibcgnueabihf/
```

执行安装脚本：

```bash
source env_install_toolchain.sh
```

## 3. 编译

### 完整编译

```bash
./build.sh all
```

默认不保存调试包；如果需要编译并保存发布包：

```bash
./build.sh allsave
```

`./build.sh` 不带参数等同于 `allsave`。

### 分步编译

修改 Buildroot 配置或 rootfs overlay 后：

```bash
./build.sh rootfs
./build.sh firmware
```

修改内核 defconfig 或 DTS 后：

```bash
./build.sh clean kernel
./build.sh kernel
./build.sh firmware
```

修改应用后（应用独立构建部署，不进入板级固件）：

```bash
./project/scripts/debug/app.sh uvc_tiny build
./project/scripts/debug/app.sh uvc_tiny deploy
```

修改媒体库后：

```bash
./build.sh clean media
./build.sh media
./build.sh firmware
```

修改 U-Boot 后：

```bash
./build.sh clean uboot
./build.sh uboot
./build.sh firmware
```

重新执行 `lunch` 切换板级或修改分区配置后，建议完整编译：

```bash
./build.sh clean all
./build.sh all
```

## 4. 固件产物

编译完成后，产物位于：

```text
output/image/
```

重点文件：

| 文件 | 说明 |
|---|---|
| `update.img` | 完整升级固件，包含 loader、参数分区和各分区镜像 |
| `download.bin` | Loader 文件 |
| `uboot.img` | U-Boot 镜像 |
| `boot.img` | 内核 + DTB + resource |
| `rootfs.img` | rootfs 分区 |
| `oem.img` | oem 分区 |
| `userdata.img` | userdata 分区 |
| `env.img` | U-Boot 环境变量分区 |

`./build.sh firmware` 会重新生成并更新这些文件。

## 5. 烧写

SDK 自带 Linux 烧写脚本：

```text
project/rkflash.sh
```

所有烧写命令默认读取 `output/image/` 下的镜像。

### 5.1 Linux udev 规则

如果设备识别异常或权限不足，安装 udev 规则：

```bash
sudo cp tools/linux/Linux_Upgrade_Tool/88-rockusb.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger
```

### 5.2 进入烧写模式

- 系统可正常启动并 SSH/ADB 登录时，可在板端执行 `rk-reboot loader`，或主机执行：

  ```bash
  ./project/scripts/debug/enter-loader.sh --wait
  ```

  板子会自动重启进入 Rockchip USB 下载模式，不需要按 BOOT 键。
  （Buildroot 里 BusyBox 自带的 `reboot loader` 不支持参数，不要用它；`rk-reboot`
  是 SDK `toolkits` 提供的 RESTART2 小工具。）
- 系统无法启动时，将 USB 连接到电脑，按住板子的 BOOT 键重新上电/连接，进入
  Loader/Maskrom 模式。

连接成功后可检查 USB 设备：

```bash
lsusb
./tools/linux/Linux_Upgrade_Tool/upgrade_tool ld
```

### 5.3 烧写完整固件（推荐）

```bash
./rkflash.sh update
```

实际执行：

```bash
tools/linux/Linux_Upgrade_Tool/upgrade_tool uf output/image/update.img
```

说明：

- `update.img` 必须已经由 `./build.sh firmware` 生成
- 烧写完成后设备自动重启
- SPI NAND 板子建议直接烧写完整 `update.img`，确保分区表、loader、U-Boot、kernel、rootfs 一致

### 5.4 单独烧写分区

```bash
./rkflash.sh boot
./rkflash.sh rootfs
./rkflash.sh oem
./rkflash.sh userdata
./rkflash.sh uboot
./rkflash.sh loader
./rkflash.sh rd
```

说明：

- `boot` 会烧写 `boot.img` 并执行 reset
- `rootfs` / `oem` / `userdata` 只写入对应分区
- 修改分区大小或 BoardConfig 后不要只烧单个分区，应重新烧写 `update.img`

## 6. 修改后的最短操作路径

| 修改内容 | 最短操作 |
|---|---|
| Buildroot defconfig | `./build.sh rootfs && ./build.sh firmware && ./rkflash.sh update` |
| Buildroot rootfs overlay | `./build.sh rootfs && ./build.sh firmware && ./rkflash.sh update` |
| 内核 defconfig / kernel driver | `./build.sh kernel && ./build.sh firmware && ./rkflash.sh update` |
| 设备树 DTS/DTSI | `./build.sh kernel && ./build.sh firmware && ./rkflash.sh update` |
| 应用代码 | `./project/scripts/debug/app.sh uvc_tiny build/deploy/run`（独立应用，不进入板级固件） |
| 媒体库 | `./build.sh media && ./build.sh firmware && ./rkflash.sh update` |
| BoardConfig / 分区表 | `./build.sh clean all && ./build.sh all && ./rkflash.sh update` |
