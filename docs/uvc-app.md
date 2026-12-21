# `uvc_app_tiny` 试跑指南（RV1106 Pico Pro Max / Buildroot）

`project/app/uvc_app_tiny` 是一个 UVC/UAC 摄像头示例，编译产物为：

- `/oem/usr/bin/rk_mpi_uvc`：主程序（UVC gadget + MPI/ISP 采集编码）
- `/oem/usr/bin/usb_config.sh`：通过 configfs 配置 USB Gadget（UVC/UAC/RNDIS）
- `/oem/usr/bin/RkLunch.sh` / `RkLunch-stop.sh`：启动/停止脚本
- `/oem/usr/share/rkuvc.ini`、`/oem/usr/share/uvc_mpi_cfg.conf`：运行参数

当前板 `RK_BUILD_APP_TO_OEM_PARTITION=y`，应用安装到独立的 `/oem` UBIFS 分区。
当前板检测到的摄像头 sensor 是 `sc3336`，默认 BoardConfig 的 IQ 列表已包含
`sc3336_CMK-OT2119-PC1_30IRC-F16.json`，满足 UVC 运行条件。

> UVC 会占用板子的 USB 口（默认变成 UVC+UAC1 设备，USB 网卡/adb 会消失）。
> 为了方便通过 SSH 继续调试，建议把 `RkLunch.sh` 里的 `usb_config.sh uac1`
> 改成 `usb_config.sh uac1_rndis`（UVC+UAC1+RNDIS 复合设备，保留 USB 网络）。
> 如果没有改，也可以提前接好 UART 串口控制台再重启。
>
> 下面命令默认通过 SSH 密码 `luckfox` 登录；建议先执行一次
> `ssh-copy-id root@172.32.0.93` 配置公钥，避免多次输入密码。

## 方式 A：快速试跑（不改 BoardConfig，利用现有板级工作区）

适合只改 UVC 应用、不想重建整个 BoardConfig/rootfs 的场景。

### 1. 只编译 UVC 应用（覆盖本次传入的 RK_APP_TYPE）

```bash
cd /home/yuan/luckfox-pico
make -C project/app RK_APP_TYPE=UVC_TINY
```

编译成功后，在 `output/out/app_out/` 下可以看到：

```text
bin/rk_mpi_uvc
bin/usb_config.sh
bin/RkLunch.sh
bin/RkLunch-stop.sh
share/rkuvc.ini
share/uvc_mpi_cfg.conf
```

### 2. 上传到板端 `/oem`（当前系统还能 SSH 登录时）

```bash
APP=output/out/app_out
ssh root@172.32.0.93 'mkdir -p /oem/usr/bin /oem/usr/share'
scp "$APP"/bin/rk_mpi_uvc "$APP"/bin/usb_config.sh \
    "$APP"/bin/RkLunch.sh "$APP"/bin/RkLunch-stop.sh \
    root@172.32.0.93:/oem/usr/bin/
scp "$APP"/share/rkuvc.ini "$APP"/share/uvc_mpi_cfg.conf \
    root@172.32.0.93:/oem/usr/share/
ssh root@172.32.0.93 'chmod +x /oem/usr/bin/rk_mpi_uvc /oem/usr/bin/usb_config.sh /oem/usr/bin/RkLunch.sh /oem/usr/bin/RkLunch-stop.sh'
```

### 3. 保留 USB 网络（推荐）

```bash
ssh root@172.32.0.93 \
  "sed -i 's#usb_config.sh uac1#usb_config.sh uac1_rndis#g' /oem/usr/bin/RkLunch.sh"
```

然后重启：

```bash
ssh root@172.32.0.93 'sync; reboot'
```

板子重启后会由 `/etc/init.d/S21appinit` 调用 `/oem/usr/bin/RkLunch.sh`，
脚本会自动：

1. 将 `/etc/init.d/S50usbdevice` 移到 `/etc/S50usbdevice`，避免与 UVC gadget 抢 USB；
2. 加载 `/oem/usr/ko/insmod_ko.sh` 中的 camera/sensor/rockit 驱动；
3. 执行 `usb_config.sh uac1_rndis` 创建 UVC/UAC/RNDIS USB gadget；
4. 启动 `rk_mpi_uvc -c /tmp/rkuvc.ini -a /oem/usr/share/iqfiles`。

### 4. 主机侧验证与出图

等待 USB 重新枚举后（主机侧 USB 网卡可能重新出现，IP 仍为 172.32.0.93）：

```bash
lsusb | grep -i -E '2207|uvc|camera'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/videoX --list-formats-ext

# 用 ffplay 预览（设备名按实际 /dev/videoX 替换）
ffplay -f v4l2 -input_format mjpeg -video_size 1280x720 -i /dev/videoX
# 或
ffplay -f v4l2 -input_format mjpeg -video_size 640x480 -i /dev/videoX
```

Windows 可用系统“相机”应用；Linux 也可用 cheese/guvcview/gstreamer。
USB 重新枚举时如果主机没识别到新设备，可拔插一次 USB 数据线或检查 `dmesg`。

### 5. 恢复成原来的 rkipc/普通 USB 网络

因为方式 A 没有执行 `./build.sh firmware`，原来的 `output/out/oem/` 和
`output/out/rootfs_uclibc_rv1106/` staging 还在，直接用同步脚本恢复即可：

```bash
export BOARD_PASSWORD=luckfox
./project/scripts/debug/update-rootfs.sh --reboot
```

它会用旧 `out/rootfs_*` 恢复 `/etc/init.d/S50usbdevice` 并删除板端 `/etc/S50usbdevice`，
同时把 `/oem` 同步回旧的 rkipc 应用内容。

## 方式 B：板级配置方式（修改 `RK_APP_TYPE` 后重新打包）

如果希望后续一直按标准 `./build.sh app/firmware` 流程构建 UVC 板级镜像：

```bash
BOARDCFG=project/cfg/BoardConfig_IPC/BoardConfig-SPI_NAND-Buildroot-RV1106_Luckfox_Pico_Pro_Max-IPC.mk
cp "$BOARDCFG" /tmp/BoardConfig-pro-max.bak

sed -i 's/^export RK_APP_TYPE=.*/export RK_APP_TYPE="UVC_TINY"/' "$BOARDCFG"

./build.sh clean app
rm -rf output/out/oem
./build.sh app
./build.sh firmware

# 保留 USB 网络（推荐）
sed -i 's#usb_config\.sh uac1#usb_config.sh uac1_rndis#g' \
  output/out/oem/usr/bin/RkLunch.sh

export BOARD_PASSWORD=luckfox
./project/scripts/debug/update-rootfs.sh --dry-run
./project/scripts/debug/update-rootfs.sh --reboot
```

如果不需要保留 USB 网络，可跳过 `sed ... uac1_rndis`，此时板端只有 UVC/UAC1，
主机 `172.32.0.93` SSH 会断开，需要用 UART 串口控制台操作。

恢复方式 B：

```bash
cp /tmp/BoardConfig-pro-max.bak "$BOARDCFG"
./build.sh clean app
rm -rf output/out/oem
./build.sh app
./build.sh firmware
./project/scripts/debug/update-rootfs.sh --reboot
```

## 常见问题

- **没有 `/dev/videoX` 或没有 UVC 设备**：先确认板子是否已经重启并运行了
  `rk_mpi_uvc`（`ps | grep rk_mpi_uvc`），检查 `/tmp/rkuvc.ini`、
  `/oem/usr/share/uvc_mpi_cfg.conf` 和 `/oem/usr/ko/insmod_ko.sh` 是否存在。
- **启动报 `insmod: ... No such file`**：当前内核的 USB Gadget 功能大多为 built-in，
  `RkLunch.sh` 对 `/oem/usr/ko/*.ko` 的 `insmod` 尝试失败不会中断脚本，属于预期噪声。
- **摄像头无图像**：确认板子连接的 sensor 与 `RK_CAMERA_SENSOR_IQFILES` 匹配（当前板为
  `sc3336`，对应 IQ 已包含），并检查 `/oem/usr/share/iqfiles/`。
- **USB 网络丢失**：回到方式 A/B 的 `uac1_rndis` 修改；或重新烧写/通过串口恢复。
- **RkLunch 被覆盖**：`project/app/uvc_app_tiny/uvc_app/CMakeLists.txt` 已安装
  `RkLunch.sh`/`RkLunch-stop.sh`，不要再手动从 rkipc 目录复制启动脚本。
