# `uvc_app_tiny` 运行与验证指南

> **这篇讲什么**：默认 Pro Max 固件里 `uvc_app_tiny` 的运行、主机侧验证、延迟/画质排查，
> 以及 UVC + CDC-NCM + ADB 复合设备的工作方式。编译/部署命令见
> [应用开发与部署](../customization/applications.md#1-构建与部署)。

当前硬件为 RV1106 + SC3336 摄像头（ISP 走 RKAIQ/VI/VPSS/VENC），板子按普通 Linux SBC
使用。**UVC solution 固件已经包含 `rk_mpi_uvc` 并会在上电时自动启动**：应用二进制、
配置和 RockIVA 模型随 `firmware` 打进 `/oem/usr`，通过 `/etc/init.d/S99uvc` 启动，
日志写在 `/tmp/app.log`。`uvc_app_tiny` 暴露 MJPEG/H264/H265（480p/720p/1080p@30），
并在 UVC 输出上叠加 RockIVA 人脸检测框；还可通过 `rve_effect` 在实时摄像头上叠加
RVE 风格化效果（默认关闭，见 §4.3）。

- 编译、部署、启停命令见 [应用开发与部署](../customization/applications.md#1-构建与部署)；
- 摄像头数据流、ISP/HDR、SC3336、增益/曝光和 MPP 能力见
  [摄像头链路、ISP、MPP 与 SC3336](camera-isp-mpp.md)；
- 历史踩坑与根因见 [常见问题与排错](../reference/troubleshooting.md#15-uvcadb-热切换dwc3-卡死与-rv1106-rgn-osd-踩坑记录)。

## 1. 连接与 USB gadget 行为

- `eth0`：板端 `192.168.10.93/24`，PC 直连侧可用 `192.168.10.10/24`；
- USB CDC-NCM：板端 `172.32.0.93`，运行 UVC 时与 USB 摄像头、ADB 共存；
  gadget 与主机侧 MAC 由 SoC 序列号派生并固定（`usb0` 首字节 `02:`、主机侧
  `06:`，本地管理单播），不会每次启动随机变化；
- root 密码 `luckfox`。

启动链按三层维护，UVC solution 的板级脚本在
`project/solutions/uvc/rootfs/overlay/`：

1. `/etc/init.d/S22luckfox-kmod` + `/usr/sbin/luckfox-kmod-load.sh`：按当前
   `uname -r` 校验并加载 `/oem/usr/ko` 内核模块；
2. `/etc/init.d/S50usbdevice` + `/usr/sbin/luckfox-usb-gadget.sh`：读取
   `/etc/luckfox-usb-gadget.mode`（UVC solution 写为 `uvc-ncm-adb`）用 configfs 创建
   UVC + CDC-NCM + ADB 复合设备；保留 ADB，不创建 MTP/UMS/UAC/RNDIS/HID；
   `/usr/bin/usbdevice` 是 no-op stub，`S99usb0config` 配置 `usb0` 地址；
3. `/etc/init.d/S99uvc`：启动 `/oem/usr/bin/rk_mpi_uvc -c /tmp/rkuvc.ini
   -a /oem/usr/share/iqfiles`，日志写入 `/tmp/app.log`；进程内同时启动 `webrtc share`
   后台服务（VI ch0/VENC ch1），不再经过 `RkLunch.sh` / `RkLunch-stop.sh` /
   `usb_config.sh`；
4. `/etc/init.d/S99webrtc`：启动 rootfs `/usr/bin/rk_webrtc` WebRTC 前端，attach 到
   `rk_mpi_uvc` 的 `/tmp/rk_cam_h264*.sock`，`/tmp/rk_webrtc.log` 为日志；UVC 主机
   同时使用同一摄像头，互不抢占。

`rk_mpi_uvc` 由 solution 的 `hooks/pre-oem.sh` 在 `firmware` 阶段编译并安装到
`/oem/usr/{bin,share}`（包含 `rkuvc.ini`、`uvc_mpi_cfg.conf` 和 RockIVA 模型）。
手动控制启动/停止：

```bash
/etc/init.d/S99uvc status
/etc/init.d/S99uvc restart
/etc/init.d/S99uvc stop
/etc/init.d/S99uvc start
```

`app.sh uvc_tiny run` 仍可用于迭代调试：启动前会切换到 `uvc-ncm-adb`，停止时杀掉
应用并切回 `ncm-adb`；因为开机已自动运行应用，手动调试前先执行
`/etc/init.d/S99uvc stop` 或 `app.sh uvc_tiny stop`。
切换 gadget 时脚本会等待 `adbd` 退出、轮询 FunctionFS endpoint 就绪并检查写 `UDC`
返回值。RV1106 5.10 vendor DWC3 的 `pullup` 超时 / `ffs_func_unbind` 问题已通过内核
补丁 `project/patches/linux/5.10.160/0004-dwc3-gadget-fix-endpoint-teardown.patch`
（公共）和 `0005-dwc3-reset-ep0-on-unresponsive-disconnect.patch`（公共），以及
UVC 方案补丁 `project/solutions/uvc/kernel/patches/0001-uvc-gadget-track-queued-usb-requests.patch`
修复并验证；当前板端运行非 RT `5.10.160 #10`（含 `0001` + `0004` + `0005`），
UVC solution 默认 BoardConfig 构建非 RT 内核，连续多次
`ncm-adb <-> uvc-ncm-adb`、应用推流/停止、H264 1080p 推流中 `kill -9` 后均可恢复
ADB/NCM，无 -110 和 `rx_complete` oops。
日常仍建议通过 `app.sh stop` 优雅停止。

旧 `RkLunch.sh` 的 USB 配置、启动/停止脚本已删除。
## 2. 主机侧验证

```bash
lsusb | grep -i -E '2207|uvc|camera'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/video0 --list-formats-ext   # 应为 MJPEG/H264/H265，无 YUYV

# 抓 5s MJPEG 验证完整链路
ffmpeg -f v4l2 -input_format mjpeg -video_size 640x480 -framerate 30 \
  -i /dev/video0 -t 5 -f null -benchmark -

# 预览
ffplay -f v4l2 -input_format mjpeg -video_size 1280x720 -i /dev/video0
```

正常时 `/dev/video0` 显示 `rk3xxx: UVC Camera`，USB 网卡仍在且可 `ping 172.32.0.93`。

## 3. 帧率低 / 卡顿

已确认 ISP 链路正常：SC3336 输出 `2304x1296@30`，MIPI 2-lane 约 510Mbps，RKAIQ 加载
`sc3336_CMK-OT2119-PC1_30IRC-F16.json`，实测 640x480 MJPEG 30fps（5s/150 帧）。

历史卡顿来自 UVC 带宽与格式：

- 旧 `streaming_maxpacket=1024` 限制 USB2 等时带宽；
- 暴露 YUYV 后主机选中 raw 格式会受带宽限制掉帧；
- 暴露超过 1080p 的格式产生大帧。

当前已改为 `streaming_maxpacket=3072`、移除 YUYV、限制到 1080p30、H265 支持 frame-based
f2、VENC 显式 `fps: 30:30`。主机侧优先选择 MJPEG（兼容性最好）或 H264/H265。

常见问题：

- **主机找不到 UVC**：`dmesg | grep -E 'uvc|configfs'` 查是否有
  `Unable to allocate streaming EP`；确认只创建一个 `uvc.gs6`，`usb0` 上 UVC + CDC-NCM
  已绑定且 UDC 有值。
- **找不到 `librkaiq.so`**：`S99uvc`/`app.sh` 启动时导出 `HOME=/oem`、
  `LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib` 和 `/oem/usr/bin` PATH；
  手工启动时保持同样环境。
- **USB 网络/ADB 丢失**：板端执行 `/usr/sbin/luckfox-usb-gadget.sh ncm-adb`
  恢复默认 CDC-NCM+ADB；若 DWC3 已因异常停止锁死，需要物理复位。
- **直接 `kill -9 rk_mpi_uvc` 后主机看不到 USB/ADB**：`#10` 下内核没有 oops，
  但 UVC 退出会 deactivate 整个复合设备且 gadget 仍停在 `uvc-ncm-adb`；通过 eth0
  执行 `/usr/sbin/luckfox-usb-gadget.sh ncm-adb` 即可恢复，或改用
  `app.sh uvc_tiny stop`。
- **无图像/出图异常**：确认 `/oem/usr/share/iqfiles/` 存在 SC3336 IQ 文件，且
  `/usr/sbin/luckfox-kmod-load.sh` 已成功加载驱动。

## 4. 延迟与启动时延

板端实测（打开 `/tmp/uvc_use_time` 调试开关）：

- 编码帧 PTS → UVC 队列：MJPEG/H264 1080p 约 38–50ms；
- USB STREAMON → 首帧：约 35–41ms；
- 主机 V4L2 抓流稳定 30fps，1080p MJPEG/H264/HEVC 均可解码。

已修复的延迟/稳定性问题：

- 事件线程改为 `select()` 等 V4L2 事件 + wake pipe，不再用 `usleep` 空转或阻塞编码线程；
- 收到 STREAMON 立即 `REQBUFS` + `STREAMON`，不等首帧编码完成；
- 编码 buffer 在主机 DQBUF 后才释放/归还 VENC，去掉每帧 2MB dummy buffer `memset`；
- VENC `buf_cnt` 从 2 降到 1，减少一帧流水线缓存；
- 修复 `VIDIOC_DQEVENT` 返回 `ENOENT` 的误报、descriptor 查找错误、关闭时
  `vbuf_info` 泄漏；
- 内核 UVC gadget 跟踪 request 是否入队，STREAMOFF 只对真正在 UDC 中的 request
  `usb_ep_dequeue`，避免 64 个未入队 request 刷 `dwc3 ... was not queued`。

**不要去掉 `camera_control_stop()` 中的 ISP deinit/init**：ISP 保持运行不重置时，下一次
`RK_MPI_VI_EnableChn` 会卡约 1 秒；保留重置时 STREAMON→首帧约 40ms。

MPP 参考见 Rockchip MPP 开发文档；当前 VI→VPSS→VENC 走 MPI 绑定，输入无需 CPU 拷贝，
只有 VENC MB → UVC dummy buffer 和 dummy buffer → USB request 两处拷贝。1080p 码流仅
几十 KB/帧，板端延迟约 40–50ms，不需要为 `low_delay` 重写 VENC 调用层。

### 主机侧延迟

板子到主机的延迟远小于 1 秒；观感约 1 秒主要来自播放器缓存/解码队列。低延迟预览：

```bash
ffplay -fflags nobuffer -flags low_delay -probesize 32 -analyzeduration 0 \
  -f v4l2 -input_format mjpeg -video_size 1920x1080 -framerate 30 -i /dev/video0
```

VLC 3.0.23 默认可打开 H264，但不建议强行 `--live-caching=0 --clock-jitter=0
--clock-synchro=0`（容易出现 late video / buffer deadlock），优先用 ffplay/mpv 或保留默认
缓存。


## 4.1 人脸检测与 OSD 叠加

- 模型：RockIVA RV1106 PFP `object_detection_pfp.data`，部署在
  `/oem/usr/share/rockiva/`；初始化后从 VI NN channel 2（640x360 NV12）抓帧推理，
  约 10 fps，结果写成线程安全快照。
- OSD：VENC channel 0 上使用 `RK_FMT_RGBA8888` overlay，分块为独立 RGN region
  覆盖画面：640×480/1280×720 使用 `<=640×368` tile（720p 为 2x2 共 4 块）；
  1920×1080 使用 2x2 共 4 块 `960×544` tile。当前 vendor RGN 对单个 1280×720
  大画布以及 1080p 的 3x3=9 个 tile 不生效（layer 0..7 及实际 region 限制），
  4 个 tile 的分块方案已验证正常。每个检测框按 tile 裁剪后绘制白框，约 25 fps 刷新。
- 防撕裂：face tile 只在检测框内容变化时标记相交的 dirty tile；所有 dirty
  canvas 先准备完，再连续调用 `RK_MPI_RGN_UpdateCanvas` 提交，避免逐 tile
  “清空-绘制-提交” 期间跨越 VENC 帧边界造成分块撕裂；RVE 统计面板使用独立的
  小 overlay region（432×144/288×96，位于左上角），不参与 face tile 更新。
- 调试：`UVC_FACE_TEST_BOX=1` 在无人脸时画一个固定测试框，便于验证链路。
- 相机较暗/无真实人脸时只验证推理与测试框；真实人脸框需把镜头对准人脸。
- 相关配置在 `uvc_mpi_cfg.conf`：`nn_enable=on`、VI NN channel 2、`osd_cfg.enable=on`、
  VENC `channel_id=0`。

## 4.2 VI 小分辨率 + RVE 统计 + OSD 实时显示

`rk_mpi_uvc` 已接入小分辨率 VI 通道 + RVE 直方图统计 + 画面实时叠加
（定义在 `uvc/uvc_rve_stats.cpp`，默认开启；之前的 Sobel 边缘检测实验已移除，
不再接入 UVC）。链路为：

```text
VI 主通道(UVC/VPSS/VENC 零拷贝保持原分辨率)
VI 小分辨率统计通道 (320×180 NV12, 2 buffer)
    -> RVE Hist（约 12 fps，取 Y 平面）
    -> 32-bucket 统计快照（RVE total_int_cnt 逐帧递增）
    -> OSD RGBA tile 直方图面板（左上角，暗底白条+均值线）-> VENC -> UVC
```

- 配置：`/oem/usr/share/uvc_mpi_cfg.conf` 的
  `common_cfg.property.param_init.rve_stats_enable`，默认 `"on"`；改为 `"off"`
  可关闭直方图面板，也可用环境变量 `UVC_RVE_STATS=0/1` 临时覆盖。修改后
  `/etc/init.d/S99uvc restart`。
- 统计通道：`rve_stats_start()` 自动在 VI 通道 0..3 中选择 UVC/NN 未占用的通道
  （当前 UVC=1、NN=2，实际选中 VI 通道 0），配置 320×180、NV12、2 buffer；
  `RK_MPI_IVE_Hist` 输出 256×`U32`，统计线程合并为 32 条柱状图并约 80ms
  更新快照一次。实测 320×180 Hist 约 0–5 ms/次（多数 0–2 ms），主链路
  640×480 / 1280×720 / 1920×1080 MJPEG 均可同时正常出流，`pd_ref=0`、无 RVE timeout。
- OSD 面板：左上角独立小 RGN region（432×144 或 288×96），内置 32 根柱状条和
  白色均值线；不再画在大 tile canvas 上，因此没有分块接缝。只有快照 `seq`
  变化时才更新该 region（约 12 fps）；暂停/关闭 RVE 统计时清空该 region。
  注意 `osd_cfg.enable` 必须为 `on` 才会创建 RGN、显示统计叠加。
- 1080p 注意：OSD 的 face tile 逻辑使用 2x2 `960×544`（4 个 region）加 1 个
  stats region 共 5 个 region，而不是 3x3 `640×368`（9 个 region）；9 个 region
  超过 RGN layer 0..7 及 vendor VENC 实际叠加限制，整组 overlay 不生效。
  4 个 face tile + 独立 stats tile 方案在 640/720/1080p 已实测可见；
  静态测试框和直方图面板不再逐帧全量重绘，避免分块撕裂。
- 驱动/算子能力与寄存器注意事项见 [RKIVE / RVE 调研与实测记录](ive-rve.md)；
  SoC 加速器统一选型、内存与实时性最佳实践，以及各单元 API/编程要点详见
  [SoC 加速器选型与最佳实践](../reference/soc-acceleration-best-practices.md) §10。

## 4.3 实时 RVE 相机图像效果（`rve_effect`，默认关闭）

除 §4.2 的 RVE 直方图面板外，`rk_mpi_uvc` 还支持把 **实时摄像头画面** 经 RVE 算子链
处理后铺满 UVC 输出，用于直观演示这些算子的实时效果。实现位于
`uvc/uvc_rve_effect.cpp/.h`，配置项为 `uvc_mpi_cfg.conf` 的
`common_cfg.property.param_init.rve_effect`（环境变量 `UVC_RVE_EFFECT` 可临时覆盖）：

```text
"rve_effect": "off"       # 默认：保持原摄像机画面 + 人脸框 + RVE 统计面板
"rve_effect": "sketch"    # Canny -> Dilate -> 反色纸面/墨色调色板（Map 已合并到 LUT）
"rve_effect": "neon"      # Canny -> Dilate -> Filter 模糊 -> Add -> 青色霓虹描边
"rve_effect": "comic"     # Canny/Dilate 描边 + OrdStat 中值 -> 6 级海报调色板
"rve_effect": "thermal"   # OrdStat 中值 -> EqualizeHist -> 铁红/热成像配色
"rve_effect": "dream"     # Filter 方框模糊 -> 与原图 Add -> 提亮/粉彩调色板
"rve_effect": "cycle"     # 每 5 秒依次切换上面 5 种效果
```

修改板端 `/oem/usr/share/uvc_mpi_cfg.conf` 后执行 `/etc/init.d/S99uvc restart`，
主机侧重新打开 UVC 流（STREAMON）生效；也可在启动进程环境设置
`UVC_RVE_EFFECT=cycle` 覆盖配置。打包默认 `"off"`，不改变原有 UVC 功能。

### 数据流与 OSD 行为

```text
ISP/RKAIQ -> VI(UVC chn=1) -> VPSS -> VENC -> UVC（主码流保持原有 30fps 链路）
                    └─ 空闲 VI 通道 0（与输出分辨率一致 NV12）
                         └─ 取 Y 平面（零拷贝物理地址）-> RVE 算子链
                              └─ 8bit/组合结果 CPU 映射调色板
                                   └─ 2~4 个 RGBA RGN overlay tile（不透明，铺满画面）
                                        └─ attach 到 VENC 输出，覆盖原画面
```

- 效果启用时，`startProcess()` 不再创建 `osd.c` 的人脸/统计 overlay，也不再启动
  `rve_stats.cpp` 的 Hist 统计线程；同时跳过 NN VI 通道配置/启动和
  `face_detect_start()`（RockIVA 线程不运行），避免无效 CPU/NPU/ISP 通道开销。
  效果设为 `off` 时自动恢复原有人脸检测、分块 OSD 与直方图统计路径。
- 效果 tile 仍遵循 1080p 限制：640×480 为 2 个 `640×368` tile（第二块 `640×112`），
  1280×720 为 4 个 `640×368` tile，1920×1080 为 4 个 `960×544` tile；所有 canvas
  先写好再连续 `RK_MPI_RGN_UpdateCanvas()`，避免 tile 边界撕裂。
- `RK_FMT_RGBA8888` 在该 overlay 路径按 little-endian 字节 **R,G,B,A** 解释，即
  `uint32` 字为 `0xFF000000 | (B<<16) | (G<<8) | R`（可写作 `AABBGGRR`）；按
  `AARRGGBB` 写会红蓝互换（纯灰度面板看不出来，彩色调色板会明显偏蓝/偏红）。
- RVE 输入取自 VI 帧 Y 平面，调用前 `RK_MPI_SYS_MmzFlushCache(blk, RK_TRUE)`；
  RVE 输出由 CPU 读取前对输出 MMZ 做 `RK_MPI_SYS_MmzFlushCache(out, RK_TRUE)`，
  与 §4.2/`project/app/rve_demo` 的 cache 约定一致。
- `OrdStatFilter` 沿用实测 raw `enMode=1` 为 3×3 中值的映射（当前 `librve.so` 与
  `rk_ive.h` 枚举名顺序不同，见 [RVE 调研实测](ive-rve.md) §3.6）。

### 拷贝与算子优化（当前实现）

- **输入零拷贝**：VI 帧 Y 平面直接以物理/虚拟地址交给 RVE（`IVE_IMAGE_S`），没有
  CPU `memcpy` 或额外 DMA 拷贝；中间算子输出都由 RVE 直接写入 MMZ，设备到设备、
  无用户态中转。
- **减少 RVE pass**：`sketch` 的反色、`comic` 的 6 级海报化、`dream` 的提亮都合并进
  256 项 CPU 调色板，省掉每帧一次全图 `RK_MPI_IVE_Map` 读+写和一块中间缓冲；
  当前各模式 RVE 次数：sketch 2、neon 4、comic 3、thermal 2、dream 2。
- **优化 RGBA 画布写出**：按 tile 计算有效宽度，行首一次定位，内层去掉每像素边界
  判断和重复坐标计算；640×480 渲染约 3–4ms，720p 约 10ms。
- **自动关闭无关链路**：效果开启时不配置/启动 NN VI 通道、不启动 RockIVA 人脸线程、
  不创建 face/stats OSD；效果关闭即恢复。
- **为什么没有用 DMA 做最后一步**：RVE DMA 只支持等字节 copy/interval copy/固定
  字节 memset，不能做 `8bit 索引 -> 32bit 调色板 RGBA` 的逐像素查表扩展；当前最后
  一步是唯一需要 CPU 参与的 3–4ms 调色板写出。若只做单色/固定色效果，可考虑直接
  修改 VENC 输入帧或 RGA 转换来进一步省掉 RGN 画布，但会破坏 VPSS→VENC 零拷贝
  绑定并增加帧生命周期/色彩空间管理复杂度，当前 640×480 30fps 和 720p 约 30fps
  的预算下没有必要。

### 实测性能（320/640 级小图算子，板端 UVC 并发）

| 输出分辨率 | tile | 效果线程帧率 | 单帧平均耗时（优化后） | 说明 |
| --- | --- | --- | --- | --- |
| 640×480 | 2 | 约 30.0 fps（源上限） | 约 5–9 ms：sketch 7 / neon 8 / comic 9 / thermal 6 / dream 5 ms | 推荐配置；其中 RVE 约 1.9–5.0ms、RGBA 渲染约 3.0–4.3ms；UVC 主码流 30fps |
| 1280×720 | 4 | sketch 29.8 fps | sketch 20.9 ms（RVE 10.9 + render 10.0） | 优化前约 14.4fps/36ms；当前已接近 30fps |
| 1920×1080 | 4 (`960×544`) | sketch 14.0 fps | sketch 55.8 ms（RVE 24.6 + render 31.3） | 可用但非流畅实时；建议 640×480 或 720p 演示 |

以上测试期间 `S99uvc` 保持运行，`pd_ref=0`、无 RVE timeout/error，`errors=0`。
优化前后对比：640×480 单帧平均耗时从最初约 7–12ms 降到约 5–9ms；1280×720 从约
14.4fps/36ms 提升到约 29.8fps/20.9ms；1080p 从约 10fps/50ms 提升到约 14fps/55.8ms
（早期统计窗口/人脸线程与算子 pass 不同，趋势下降、误差范围内）。关闭 NN/人脸识别
对 640×480 帧率提升不明显（已到 30fps 源上限），主要释放单核 CPU/NPU、去掉
640×360 VI 通道；720p/1080p 同时受益于少一次 Map、渲染循环优化和 NN 关闭。
若需固定某一种效果而非轮播，把 `rve_effect` 设为对应模式名即可；日志
`rve effect: started mode=...`、`fps=... avg=..ms rve=..ms render=..ms errors=...`
可在 `/tmp/app.log` 查看。

## 4.4 WebRTC 浏览器实时预览（UVC solution 内置，可与 USB UVC 同时使用）

UVC solution 的 `rk_mpi_uvc` 进程内新增 `webrtc share` 后台服务：复用同一摄像头/ISP
会话，使用独立 VI ch0 直连 VENC ch1 编码 H.264，通过 Unix socket
`/tmp/rk_cam_h264.sock` 输出，并通过 `/tmp/rk_cam_h264_ctl.sock` 接收分辨率/码率
配置；USB UVC 主码流仍走 VI ch1 -> VPSS grp0 -> VENC ch0，因此主机抓 UVC 流与浏览器
WebRTC 预览可以同时 30fps 运行。

`solution/uvc` 的 `pre-oem` 钩子已经把 Go/Pion 前端 `rk_webrtc` 编译到 rootfs
`/usr/bin/rk_webrtc`，并由 `/etc/init.d/S99webrtc` 开机自启（与 `S99uvc` 一起）。

```bash
export BOARD_PASSWORD=luckfox
./project/scripts/debug/app.sh rk_webrtc build   # 需 Go 1.24+
./project/scripts/debug/app.sh rk_webrtc deploy  # rootfs:/usr/bin/rk_webrtc + S99webrtc
./project/scripts/debug/app.sh rk_webrtc run     # 确保 S99uvc 运行，重启 attach 前端
./project/scripts/debug/app.sh rk_webrtc status
./project/scripts/debug/app.sh rk_webrtc stop    # 只停前端，UVC 继续运行
```

默认 1280×720@30、4000 kbps；网页顶部可选 16:9 分辨率
（640×360/960×540/1280×720/1920×1080）和码率（1/2/4/6/8/12 Mbps），应用后自动
重连；只改码率走 VENC 属性原地更新，不打断 ISP；改分辨率时 UVC 空闲则复位 ISP/3A
以防画面发黄，UVC 正在推流则跳过复位以免打断 USB 抓流。浏览器打开 `http://192.168.10.93:8080/`（eth0）或
`http://172.32.0.93:8080/`（USB NCM）。

USB gadget 的帧间隔脚本也已修正为单值 `333333`（30fps）；之前多行写入会被
`f_uvc` 只保留最后一行，导致主机协商到 MJPEG/H264 5fps、HEVC 15fps，并透过共享
ISP 拖慢 WebRTC。注意 RV1106 实际只有 VI ch0/1/2 可用，WebRTC 占用 ch0 时 UVC 的
RVE 统计/风格化效果会跳过（人脸检测与 OSD 人脸框仍正常）。完整架构、共享通道、
`/config` API、实测数据和排错见 [WebRTC 浏览器实时摄像头](webrtc-camera.md)。

## 5. 图像发暗 / 噪点大 / 颜色异常

现象：反复开关 UVC 后画面变暗、灰绿、噪点多；`/proc/rkisp-vir0` 中 `GAMMA_OUT`、
`CCM`、`LSC`、`AWBGAIN`、`BAY3D` 多为 `OFF`，`dmesg` 出现：

```text
rkisp-vir0: waiting on params stream on event timeout
rkisp rkisp-vir0: can not get first iq setting in stream on
```

根因：STREAMOFF 时在 VI/VENC 未停干净前触发 `camera_control_stop()`，下一个 STREAMON
与 3A 初始化并发，ISP 收不到首帧 IQ。当前修法：STREAMOFF 先同步
`uvc_control_streamoff()` 停 VI/VENC，再同步 `camera_control_stop()` 重置 3A/ISP，
完成后才允许下一次 STREAMON。

诊断（推流时）：

```bash
cat /proc/rkisp-vir0 | grep -E 'AWBGAIN|CCM|LSC|GAMMA_OUT|BAY3D|CPROC|HDRDRC|RAWAWB'
dmesg | grep -iE 'params stream|first iq|bay3d|MIPI drop'
grep -a -E 'sof disorder|stats disorder|AWB stats invalid' /tmp/app.log
```

正常时关键模块为 `ON(...)`；连续 6 次快速开关后仍应全部 `ON`，亮度一致。
SC3336 使用 `/oem/usr/share/iqfiles/sc3336_CMK-OT2119-PC1_30IRC-F16.json`，低照度/失焦会
放大噪点和模糊，不要仅凭暗室近摄判断 ISP 异常。

SPI NAND 在频繁启停/强杀应用后可能出现 SFC 超时与 UBIFS 只读；避免 `kill -9` 和循环
重建 pipeline，并参考 [常见问题与排错](../reference/troubleshooting.md) 的 SFC 条目。

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
