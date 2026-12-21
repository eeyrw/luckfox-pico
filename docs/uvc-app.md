# `uvc_app_tiny` 试跑指南（RV1106 Pico Pro Max / SBC 方式）

当前硬件是 **SC3336 摄像头（ISP 走 RKAIQ/VI/VPSS/VENC）**。`uvc_app_tiny` 把板端摄像头
采集、ISP、H264/MJPEG 编码后映射成一个 USB UVC 设备；把板子当作普通 Linux SBC：
基础系统不自启任何应用，单独编译、部署、手动运行。

板端在线方式：

- `eth0` 调试网口：板端静态 `192.168.10.93/24`（PC 直连侧可用 `192.168.10.10/24`）
- USB CDC-NCM 网口：板端 `172.32.0.93`（UVC 运行时与 USB 摄像头共存）

```bash
cd /home/yuan/luckfox-pico
export BOARD_PASSWORD=luckfox

# 1. 编译单个 app（输出在 output/out/apps/uvc_app_tiny/）
./project/scripts/debug/app.sh uvc_tiny build

# 2. 部署到板端 /oem/usr
./project/scripts/debug/app.sh uvc_tiny deploy

# 3. 手动启动（不注册开机自启 daemon；日志在板端 /tmp/app.log）
./project/scripts/debug/app.sh uvc_tiny run

# 查看状态/日志；停止时恢复默认 CDC-NCM+ADB
./project/scripts/debug/app.sh uvc_tiny status
./project/scripts/debug/app.sh uvc_tiny stop
```

也可以一步完成：

```bash
./project/scripts/debug/app.sh uvc_tiny all
```

如果 USB 网卡不可用，可以指定 eth0 地址操作：

```bash
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 deploy
./project/scripts/debug/app.sh uvc_tiny --host 192.168.10.93 run
```

手工等价命令：

```bash
make -C project/app/uvc_app_tiny RK_APP_TYPE=UVC_TINY \
  RK_APP_OUTPUT=$PWD/output/out/apps/uvc_app_tiny

APP=$PWD/output/out/apps/uvc_app_tiny
rsync -a "$APP/bin/" root@192.168.10.93:/oem/usr/bin/
rsync -a "$APP/share/" root@192.168.10.93:/oem/usr/share/
ssh root@192.168.10.93 'nohup sh /oem/usr/bin/RkLunch.sh >/tmp/app.log 2>&1 </dev/null &'
```

USB gadget 配置说明：

- `RkLunch.sh` 不再移动 `/etc/init.d/S50usbdevice`，而是写入
  `/tmp/.usb_config`（`usb_uvc_en` + `usb_ncm_en`）后重启 `S50usbdevice`。
- 因此复合设备同时包含 UVC 摄像头 + CDC-NCM 网卡（标准 USB Ethernet，Linux/Windows 均支持），
  `usb0` 保持 `172.32.0.93`；
  运行期间临时停掉 `S99usb0config` 避免它重复重启 gadget。
- 停止脚本会清除 `/tmp/.usb_config`，恢复默认 CDC-NCM + ADB 配置；旧 RNDIS 仍可通过
  `/tmp/.usb_config` 中的 `usb_rndis_en` 显式启用。
- RV1106 UDC 端点有限，UVC 只能使用单个 function（`uvc.gs6`）。旧的
  `usb_config.sh` 默认 `UVC_MULTI=off`，避免创建多个 UVC function 导致
  `Unable to allocate streaming EP`。

主机侧验证与采集：

```bash
lsusb | grep -i -E '2207|uvc|camera'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/video0 --list-formats-ext

# 抓几帧 MJPEG 验证 SC3336 -> ISP -> 编码 -> UVC 整条链路
ffmpeg -f v4l2 -input_format mjpeg -video_size 640x480 -i /dev/video0 \
  -frames:v 5 -y /tmp/uvc_%02d.jpg

# 或预览
ffplay -f v4l2 -input_format mjpeg -video_size 1280x720 -i /dev/video0
```

正常时应同时看到：

- USB 复合设备包含 Video Control / Video Streaming 和 CDC-NCM 接口
- 主机 `/dev/video0` 出现，`v4l2-ctl --list-devices` 显示 `rk3xxx: UVC Camera`
- USB 网卡（`usb0`/`cdc_ether`）仍在，`ping 172.32.0.93` 正常

常见问题：

- **HOST 找不到 UVC 设备**：先 `dmesg | grep -E 'uvc|configfs'` 看是否
  `Unable to allocate streaming EP`（多个 UVC function 导致）；确保只有一个
  `uvc.gs6` function，且 `usb0` 上 UVC + CDC-NCM 都已绑定、`UDC` 有值。
- **应用启动报 `librkaiq.so` 找不到**：`RkLunch.sh` 已导出
  `HOME=/oem`、`LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib` 和 `/oem/usr/bin` PATH。
- **USB 网络丢失**：执行
  `rm -f /tmp/.usb_config; /etc/init.d/S50usbdevice restart` 恢复默认 CDC-NCM+ADB。
- **SC3336 无图像/出图异常**：确认 `/oem/usr/share/iqfiles/` 存在
  `sc3336_CMK-OT2119-PC1_30IRC-F16.json`，`RkLunch.sh` 会加载
  `/oem/usr/ko/insmod_ko.sh` 的 sensor/ISP/视频驱动和 IQ。
