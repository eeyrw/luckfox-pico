# `uvc_app_tiny` 试跑指南（RV1106 Pico Pro Max / SBC 方式）

当前硬件是 **SC3336 摄像头（ISP 走 RKAIQ/VI/VPSS/VENC）**。`uvc_app_tiny` 把板端摄像头
采集、ISP、H264/MJPEG 编码后映射成一个 USB UVC 设备；把板子当作普通 Linux SBC：
基础系统不自启任何应用，单独编译、部署、手动运行。

> 摄像头到 UVC 的完整数据流、ISP/MPP 能力、HDR、SC3336 低分辨率模式、
> sensor 增益/曝光 I2C 控制、低延迟和 ISP 掉参数排查等详细调研见
> [camera-isp-mpp-notes.md](camera-isp-mpp-notes.md)。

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
- UVC 不再暴露未压缩 YUYV，只暴露硬件 VENC 编码格式：MJPEG、H264、H265，
  分辨率统一为 640x480 / 1280x720 / 1920x1080 @30fps；同时将
  `streaming_maxpacket` 设为 3072（USB2 高速高带宽等时端点上限 24MB/s）。
- H264/H265 走硬件 VENC（frame-based f1/f2）；PC 端需要支持对应 UVC
  payload 的播放器（例如 PotPlayer），Windows 自带相机/浏览器通常优先用
  MJPEG。`uvc_mpi_cfg.conf` 已显式设置 `fps: 30:30`。

主机侧验证与采集：

```bash
lsusb | grep -i -E '2207|uvc|camera'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/video0 --list-formats-ext

# 查看暴露的格式（应为 MJPEG / H264 / H265，无 YUYV）
v4l2-ctl -d /dev/video0 --list-formats-ext

# 抓几帧 MJPEG 验证 SC3336 -> ISP -> VPSS -> MPP VENC -> UVC 整条链路
ffmpeg -f v4l2 -input_format mjpeg -video_size 640x480 -framerate 30 \
  -i /dev/video0 -t 5 -f null -benchmark -

# 或预览（指定 MJPEG，避免默认打开高速/raw 格式）
ffplay -f v4l2 -input_format mjpeg -video_size 1280x720 -i /dev/video0
```

## 帧率低 / 卡顿排查结论

1. **ISP 链路本身正常**：日志确认 SC3336 工作在 `2304x1296@30fps`，
   `rkcif-mipi-lvds` + CSI2 DPHY 510Mbps 已开流，`rkisp` 时钟 198MHz，
   RKAIQ 加载 `sc3336_CMK-OT2119-PC1_30IRC-F16.json` 并正常
   `init/prepare/start`，MPP VENC 创建通道且帧率配置 30fps。
   实测主机强制 `mjpeg 640x480@30` 5 秒收到 150 帧（30fps）。
2. **卡顿来源是 UVC 带宽和格式选择**：
   - 旧 `S50usbdevice` 的 `streaming_maxpacket` 是默认 1024，
     USB2 等时上限只有约 8MB/s；
   - 描述符暴露了 YUYV 640x480/1280x720，640x480 YUYV@30 本身就需要
     18.4MB/s，主机一旦选到 raw YUYV 就会被带宽限制到十几帧甚至几帧；
   - 旧描述符还暴露了 2560x1440/2592x1944 MJPEG，超过 app 配置上限
     1920x1080，也容易产生巨大帧和卡顿。
3. **修复**：`streaming_maxpacket=3072`；移除 YUYV；MJPEG/H264/H265
   只保留到 1080p30；增加 H265 frame-based f2；`uvc_mpi_cfg.conf` 显式
   设置 VENC `fps: 30:30`。主机侧请选择 MJPEG（兼容性最好）或 H264/H265
   （PotPlayer 等支持 UVC 帧格式的播放器，码率更低更省带宽）。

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

## 延迟与启动时延排查（2026-12）

主机侧与板端实测（`/tmp/uvc_use_time` 调试开关）：

- 板端编码→UVC 队列：MJPEG 1080p 约 38–50ms，H264 1080p 约 47–50ms；
- USB STREAMON→首帧：约 35–41ms；
- 主机 V4L2 抓流稳定 30fps，1080p MJPEG / H264 / HEVC 均可解码。

已修复的延迟/稳定性问题：

- `rk_mpi_uvc` 原来的事件线程会在 `uvc_get_enc_data()` 里 `usleep` 等编码帧
  （最长 30–60ms），还会在 STREAMOFF 后通过 `select` + `usleep` 空转。现在改为
  `select()` 等待 V4L2 事件 + wake pipe，编码线程有新帧时用 pipe 唤醒，事件线程
  只做非阻塞的 DQBUF/QBUF；控制请求不会被视频路径卡住。
- 收到 USB STREAMON 后立即 `VIDIOC_REQBUFS` + `VIDIOC_STREAMON`，不再等第一帧
  编码完成才完成主机 `SET_INTERFACE` 状态阶段。
- 编码 buffer 改为等主机 DQBUF/释放 MPI 帧之后才归还给 VENC（原来 QBUF 后立刻
  归还 descriptor，descriptor 可能在释放前被下一帧覆盖，而且在途帧数不受控）。
  现在同时在途的帧数受 V4L2 输出 buffer 数和 VENC stream buffer 数约束。
- 去掉每帧对 2MB dummy buffer 的 `memset`，避免每帧白写约 60MB/s 内存带宽，
  降低 CPU/DDR 压力和延迟。
- H264/H265 VENC `buf_cnt` 从 2 降到 1（`uvc_mpi_cfg.conf`），减少一帧流水线
  缓存；1080p30 实测帧率不受影响。
- 修复了 UVC gadget 的 `VIDIOC_DQEVENT` 返回 `ENOENT` 时的误报日志、缓存
  descriptor 查找错误返回、关闭时 `vbuf_info` 泄漏等问题。
- 内核 UVC gadget 驱动记录每个 USB request 是否已入队，STREAMOFF/关闭时只对真正
  在 UDC 中的 request 调 `usb_ep_dequeue`，避免原来对 64 个未入队 request 调
  dequeue 刷 `dwc3 ... was not queued` 并可能导致控制端点无响应。

注意：**不要去掉 `camera_control_stop()` 里的 ISP deinit/init**。实测如果 ISP 在
USB streamoff 后保持运行，下次 `RK_MPI_VI_EnableChn` 会稳定卡约 1 秒才返回；
保留 ISP 重新初始化时 STREAMON→首帧只要约 40ms。

MPP 参考：
[Rockchip_Developer_Guide_MPP_CN.md](https://github.com/rockchip-linux/mpp/blob/develop/doc/Rockchip_Developer_Guide_MPP_CN.md)。
当前 VI→VPSS→VENC 走 MPI 绑定，输入图像不需要 CPU 拷贝；`RK_MPI_VENC_GetStream`
直接拿到 MB，再由 UVC app 拷贝进 UVC dummy buffer（H264 1080p 每帧几十 KB，开销
很小）。MPP 的 `MppEncCfg` 有 `base:low_delay`，但 RK `RK_MPI_VENC` 封装没有
直接暴露该参数；按现有实测板端编码链路延迟已约 40–50ms，无需为了 `low_delay`
重写整个 VENC 调用层。

### 主机侧延迟说明

板子到主机的部分远小于 1 秒；看到约 1 秒级延迟主要来自主机播放器：

- VLC 默认会选 1920x1080 H264，并带有 live 缓存（默认约 300ms）、解码线程和
  显示/合成队列；整体到屏幕可能到 0.5–1s。
- 想要低延迟预览建议用 `ffplay`/`mpv` 并关闭 probe/缓冲，例如：

```bash
ffplay -fflags nobuffer -flags low_delay -probesize 32 -analyzeduration 0 \
  -f v4l2 -input_format mjpeg -video_size 1920x1080 -framerate 30 -i /dev/video0
```

把 `-input_format mjpeg` 换成 `h264` 也可以（主机需要 H264 解码器）。
VLC 3.0.23 对 `v4l2:///dev/video0` 默认能正常打开 H264；但实测加
`--live-caching=0 --clock-jitter=0 --clock-synchro=0` 会出现
`more than 5 seconds of late video` 或 `buffer deadlock prevented`，不建议这样
硬关 VLC 时钟，优先换 `ffplay`/`mpv` 或保留默认缓存。

## 图像发暗/噪点大/颜色异常（ISP 未拿到首个 IQ 参数）

现象：刚上电第一画面正常，但反复打开/关闭 UVC 后图像变暗、噪点多、颜色灰绿；
`/proc/rkisp-vir0` 里 `GAMMA_OUT`、`CCM`、`LSC`、`AWBGAIN`、`BAY3D` 等多为
`OFF`，`dmesg` 出现：

```text
rkisp-vir0: waiting on params stream on event timeout
rkisp rkisp-vir0: can not get first iq setting in stream on
```

根因：STREAMOFF 时如果在 VI/VENC 还没停干净时就异步触发
`camera_control_stop()`（`rk_isp_deinit`/`rk_isp_init`），下一个 STREAMON
会和 3A 初始化并发，导致 ISP 收不到首帧 IQ 参数。这是之前重构 UVC 事件顺序
时引入的回归：`set_uvc_control_stop()` 被提前到 `uvc_control_streamoff()` 之前，
主循环的 ISP 重置与流停止/重启发生竞争。

修复：`UVC_EVENT_STREAMOFF` 先同步执行 `uvc_control_streamoff()`（停 VI/VENC），
停止完成后再同步调用 `camera_control_stop()` 重置 3A/ISP，全部完成才允许下一个
STREAMON。实测连续 6 次快速打开/关闭后，`/proc/rkisp-vir0` 的
`GAMMA_OUT/CCM/LSC/AWBGAIN/BAY3D/RAWAWB` 均保持 `ON`，`dmesg` 无 params
timeout / first iq 报错，`/tmp/app.log` 无 `sof disorder`/`AWB stats invalid`，
首帧和循环后的画面亮度一致（mean luma 约 96，无变暗）。

诊断命令（板端在推流时执行）：

```bash
cat /proc/rkisp-vir0 | grep -E 'AWBGAIN|CCM|LSC|GAMMA_OUT|BAY3D|CPROC|HDRDRC|RAWAWB'
dmesg | grep -iE 'params stream|first iq|bay3d|MIPI drop'
grep -a -E 'sof disorder|stats disorder|AWB stats invalid' /tmp/app.log
```

正常时关键 ISP 模块应为 `ON(...)`，`BAY3D` 为 `ON(...)`；如果仍是 `OFF(0x0)`，
优先检查 `/tmp/app.log` 里的 ISP/3A 初始化顺序和 `dmesg` 的 `params stream on
event timeout`。另外 SC3336 模组使用
`/oem/usr/share/iqfiles/sc3336_CMK-OT2119-PC1_30IRC-F16.json`，这是正确的
CMK-OT2119-PC1 模组 IQ；低照度/近距离失焦会放大噪点和模糊，不要只凭暗室近摄
判断 ISP 参数错误。
