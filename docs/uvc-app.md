# `uvc_app_tiny` 试跑指南（RV1106 Pico Pro Max / SBC 方式）

把板子当作普通 Linux SBC：基础系统不自启任何应用；单独编译 `uvc_app_tiny`，
把产物 rsync 到板端 `/oem/usr`，需要时手动运行即可。不需要改 BoardConfig，
也不需要重打 `update.img`。

板端在线时（当前默认 `root` / `luckfox`，USB 网地址 `172.32.0.93`）：

```bash
cd /home/yuan/luckfox-pico
export BOARD_PASSWORD=luckfox

# 1. 编译单个 app：输出在 output/out/apps/uvc_app_tiny/
./project/scripts/debug/app.sh uvc_tiny build

# 2. 只部署到板端 /oem/usr
./project/scripts/debug/app.sh uvc_tiny deploy

# 3. 手动启动（不会注册开机自启 daemon）
./project/scripts/debug/app.sh uvc_tiny run

# 查看进程和 /tmp/app.log
./project/scripts/debug/app.sh uvc_tiny status

# 停止
./project/scripts/debug/app.sh uvc_tiny stop
```

也可以一步完成：

```bash
./project/scripts/debug/app.sh uvc_tiny all
```

也可以不通过脚本，直接手工执行等价命令：

```bash
# 编译到独立输出目录，不污染默认 app_out
make -C project/app/uvc_app_tiny RK_APP_TYPE=UVC_TINY \
  RK_APP_OUTPUT=$PWD/output/out/apps/uvc_app_tiny

APP=$PWD/output/out/apps/uvc_app_tiny
rsync -a "$APP/bin/" root@172.32.0.93:/oem/usr/bin/
rsync -a "$APP/share/" root@172.32.0.93:/oem/usr/share/
ssh root@172.32.0.93 'nohup sh /oem/usr/bin/RkLunch.sh >/tmp/app.log 2>&1 </dev/null &'
```

> 注意：`uvc_app_tiny` 的 `RkLunch.sh` 默认调用 `usb_config.sh uac1`，
> 会把 USB gadget 切成 UVC+UAC1，原来的 USB RNDIS 网卡（`172.32.0.93`）
> 会消失，导致 SSH 断开；它还会把 `/etc/init.d/S50usbdevice` 移到
> `/etc/S50usbdevice`。建议先接好 UART 串口；如果希望边调边保留 USB 网，
> 可以先改板端 `/oem/usr/bin/RkLunch.sh` 中的 `usb_config.sh uac1`
> 为 `usb_config.sh uac1_rndis`，再运行并重新连接 USB 网卡。
>
> 如果运行后再也连不上 USB 网，可在串口/其他登录方式下执行：
> `mv /etc/S50usbdevice /etc/init.d/S50usbdevice 2>/dev/null; reboot`。

主机侧验证：

```bash
lsusb | grep -i -E '2207|uvc|camera'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/videoX --list-formats-ext

# 预览（设备号按实际替换）
ffplay -f v4l2 -input_format mjpeg -video_size 1280x720 -i /dev/videoX
```

如果摄像头没有出图：

- 确认板端有 `/oem/usr/share/iqfiles/`（当前 base 固件已包含 `sc3336` 等 IQ）。
- 确认 `/oem/usr/ko/insmod_ko.sh` 存在，`RkLunch.sh` 会加载 sensor/video 驱动。
- `app.sh uvc_tiny status` 查看进程；或 `ssh ... 'cat /tmp/app.log'`。
