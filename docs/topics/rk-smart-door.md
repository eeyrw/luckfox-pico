# `rk_smart_door` 调研与当前平台可行性分析

> **这篇讲什么**：`project/app/rk_smart_door` 的源码结构、硬件依赖、RV1106 可行性评估和
> 后续改造建议；当前只是调研，不随默认固件构建。

本文先把从 `project/app/archive/rk_smart_door` 移出的 Rockchip Smart Door demo 拆清楚：
它有哪些变体、各自依赖什么硬件、`RV1106_NORMAL` 变体实际跑什么流程，以及在当前
Luckfox Pico Pro Max（RV1106G3 / SC3336 / 无显示屏 / SPI NAND / PREEMPT_RT）上哪些
能直接用、哪些需要改、哪些需要额外硬件。

当前只完成了目录移出和调研，**还没有修改应用业务代码或部署到板端**。目录已移到
`project/app/rk_smart_door/`，原 `archive/` 下不再保留。

## 1. 结论速览

### 1.1 这个项目是什么

这是 Rockchip 的 Smart Door / 智能门锁参考 demo，不是单独的“带屏幕 GUI 应用”：

- 共 4 个变体：
  - `rv1106_normal/`：普通摄像头 + 音频/RTSP/UVC 的无屏幕版本；
  - `rv1106_rmsl/`：带人脸识别（RMSL）和 SC035GS 人脸 sensor 的版本；
  - `rv1106_ir_face/`：双目/IR 人脸识别版本；
  - `rv1103_rmsl311/`：RV1103 + RMSL 人脸版本。
- 源码里**没有** LVGL、DRM 显示、framebuffer、触摸屏或 LCD 驱动逻辑；所谓
  “显示”预览，在这份代码里本来就是通过 **UVC（USB 摄像头）或 RTSP** 输出画面。
- 主功能框架：
  - `common/rockit`：VI/VPSS/VENC/AI/AENC/ADEC/AO 与 RTSP 封装；
  - `common/isp` + `common/rkaiq_3A`：RKAIQ ISP/3A 与媒体管线；
  - `common/uvc`：老版本 UVC gadget 应用栈（输出 UVC 预览）；
  - `common/face`、`common/uart`、`common/smart_ir`：人脸、门锁 MCU 串口、
    智能 IR 等扩展，主要服务 RMSL/IR_FACE/门锁变体；
  - `common/uvc/usb_config.sh`：老版 USB gadget 配置脚本。

### 1.2 当前 Pro Max 平台能做什么

当前平台：RV1106G3（单核 Cortex-A7）、180 MB 内存、SC3336 摄像头、无显示屏/触摸/
麦克风/扬声器，当前内核 `5.10.160-rt89 #8 PREEMPT_RT`，`/dev/snd/seq` 可用，
内核含 UVC gadget 支持，rootfs 有伪文件系统/驱动库和 `/etc/iqfiles`（SC3336/SC4336
IQ）。

可以做的：

1. **`rv1106_normal` 已经能交叉编译通过**：
   ```bash
   make -C project/app/rk_smart_door \
     RK_APP_TYPE=SMART_DOOR_RV1106_NORMAL \
     RK_APP_OUTPUT=$PWD/output/boards/pro-max-nand-uvc/build/out/apps/rk_smart_door
   ```
   产物 `bin/smart_door` 约 9 MB（ARM/uClibc，静态链接 rockit/MPP/RKAIQ/RGA 等，
   动态依赖只有 libc/libgcc），并安装 `rkuvc.ini`、`uvc_mpi_cfg.conf`、
   `usb_config.sh`。
2. **UVC 显示方向可行**：当前板子 UVC+NCM（+ADB）复合 gadget 方案已在 `uvc_app_tiny`
   上验证过（板级 `luckfox-usb-gadget.sh uvc-ncm-adb`），主机侧 `/dev/video0` 枚举为
   `rk3xxx: UVC Camera`；smart door 的
   `rv1106_normal` 本身也带 UVC 预览路径，可用 UVC 作为“无屏显示”。
3. **其余非显示屏功能可部分验证**：RTSP 推流、UVC 预览；音频 AI/AO、串口门锁、
   IR、Wiegand 等需要外接硬件/门锁外设，当前不能完整验证。

当前不能直接用的：

1. **人脸识别/IR 双摄变体**需要 SC035GS、双目/IR camera 或多 media 节点布局，
   当前 Pro Max 只有单路 SC3336；`common/face` 里的 125 MB 模型/库和
   `/userdata/lib` 标定数据也不是当前硬件配置，不适合作为首轮验证。
2. **没有显示屏 GUI**，这份源码本身不存在 LCD UI 代码，不需要也无法在 Pro Max 上
   直接跑“屏幕显示”；只能用 UVC（推荐）或 RTSP。
3. **当前板端模块与 RT 内核不匹配**：`/oem/usr/ko` 下的 41 个 `.ko` vermagic 仍是
   `5.10.160`（旧非 RT 内核），而当前运行 `5.10.160-rt89`；smart door 所需的
   `sc3336.ko`、`video_rkcif.ko`、`video_rkisp.ko`、`phy-rockchip-csi2-dphy*.ko`、
   `mpp_vcodec.ko`、`rockit.ko` 等在加载前必须同步为匹配内核的版本，否则会报
   `disagrees about version of symbol`。
4. **空间**：当前 `/oem` 约 20.2 MB、仅剩约 3.9 MB；`smart_door` 二进制约 9 MB，
   不能按默认 `RK_BUILD_APP_TO_OEM_PARTITION=y` 路径直接放进 `/oem/usr/bin`，需要
   放 rootfs（rootfs 剩余约 48 MB），或裁剪/拆包。

## 2. 源码结构与各变体

```text
project/app/rk_smart_door/
├── Makefile
└── smart_door/
    ├── CMakeLists.txt
    ├── rv1106_normal/        # 当前平台唯一可考虑的变体（无屏，UVC/RTSP）
    ├── rv1106_rmsl/          # 人脸/RMSL，依赖 SC035GS 等
    ├── rv1106_ir_face/       # 双摄/IR 人脸
    ├── rv1103_rmsl311/       # RV1103 + RMSL
    └── common/
        ├── rockit/           # 媒体管线、VENC、音频、RTSP
        ├── isp/              # RKAIQ/ISP 封装
        ├── rkaiq_3A/         # rkaiq_3A_server（注意有 Thunder Boot 专用逻辑）
        ├── uvc/              # 老版 UVC gadget/PCM 预览栈
        ├── uart/             # 门锁 MCU 串口协议
        ├── smart_ir/         # 智能 IR 控制
        └── face/             # 125 MB 人脸模型/库/工具（normal 未使用）
```

各变体的关键差异：

| 变体 | 主要用途 | 关键依赖/问题 | 当前 Pro Max |
| --- | --- | --- | --- |
| `SMART_DOOR_RV1106_NORMAL` | 普通摄像头 USB UVC/RTSP + 音频 | 硬编码 sensor `sc3338`、启动 debug 拉流、老 UVC 栈 | **可编译；需改造后验证** |
| `SMART_DOOR_RV1106_RMSL` | 人脸识别门锁 | SC035GS/gc2093、媒体节点 media1/3/4、face algo、wifi/uart | 缺硬件与标定，暂不适用 |
| `SMART_DOOR_RV1106_IR_FACE` | 双目/IR 人脸 | 双 camera/IR、`/oem/usr/share/models`、`/userdata/lib`、opencv/rknn | 缺硬件，暂不适用 |
| `SMART_DOOR_RV1103_RMSL` | RV1103 门锁人脸 | RV1103 + SC035GS、RMSL 库 | SoC/传感器不匹配 |

`rv1106_normal` 的 CMake 只把 `common/rockit`、`common/uvc`、`common/isp`、
`common/mediactl`、`common/rkaiq_3A`、`common/smart_ir` 编入；**不编 `common/face`、
`common/uart`**。`common/face` 等大文件保留只是为了保留归档项目的完整性，后续可
按需裁掉或留作参考。

## 3. `RV1106_NORMAL` 实际流程

### 3.1 `main.c` 启动流程

`smart_door/rv1106_normal/main.c` 目前执行：

1. `RK_MPI_SYS_Init()`
2. `rk_param_init(NULL)`：默认读 `/usr/share/rkuvc.ini`
3. `rk_isp_configure_media_pipeline(0)`：调用 `rk_aiq_uapi2_sysctl_enumStaticMetas`、
   `rk_aiq_uapi2_sysctl_preInit_scene`，从 `rkuvc.ini` 的
   `isp:scenario` / `normal_scene` / `isp.0.blc:hdr` 取场景和 HDR 配置
4. `rkaiq_3a("sc3338", false)`：扫描 `/dev/media0..4`，匹配 sensor
   entity 名称后启动 `engine_thread`
5. `rk_isp_setExpSwAttr(0, ctx)`：设置 AIQ 上下文并从 ini 应用 ISP 参数
6. `#ifdef ENABLE_GET_STREAM` 调用 `GetMediaBuffer0()`：**遗留调试代码**
7. 打开 `/tmp/smart_door.ini` 循环读取控制命令：
   - `rtsp_start` / `rtsp_stop`
   - `ai` / `ao`
   - `uvc_start` / `uvc_stop`
   - `exit`

关键问题：

- **sensor 名写死为 `sc3338`**：当前板端 IQ 目录
  `/etc/iqfiles -> ../oem/usr/share/iqfiles` 只有 `sc3336`、`sc4336`、`mis5001`
  （当前 Pro Max 摄像头是 SC3336），`rkaiq_3a` 会找不到 sensor，直接返回 NULL；
  必须改为 `sc3336`（或做成参数/从 media 节点探测）。
- **`GetMediaBuffer0()` 在 UVC/RTSP 管线创建前就等待 VENC channel 0**：当前没有
  VENC 实例，`RK_MPI_VENC_GetStream(0, ..., 1000)` 会超时/阻塞约 30 次并写
  `/tmp/venc-test.h264`；这是明显的遗留调试代码，必须禁用/删除。
- **`rkaiq_3A_server.c` 的 `init_engine()` 含 Thunder Boot 路径**：
  `get_cmd_val("rk_iqbin_addr"/"rk_iqbin_size")` 从 `/proc/cmdline` 取地址，
  `mmap("/dev/mem")` 并 `rk_aiq_uapi2_sysctl_preInit_iq_addr()`；当前普通启动的
  cmdline 没有 `rk_iqbin_addr`/`rk_iqbin_size`，这条路径很可能失败/退出。
  当前 `uvc_app_tiny` 使用的是标准 `rk_isp_init()`（`sample_common_isp_init()` +
  `sample_common_isp_run()`），不需要 Thunder Boot cmdline；因此 `rv1106_normal`
  需要切换到标准 `rk_isp_init` 流程，或给 `rkaiq_3A_server` 增加普通启动 fallback。
- **无自动启动 UVC**：启动后必须外部写 `echo uvc_start > /tmp/smart_door.ini` 才会
  创建 UVC 线程；若直接用 UVC 作验证显示，建议改为主流程自动启动 UVC（或提供
  启动脚本），并补全 `uvc_stop`/`exit` 的线程回收。
- **clean-up 不完整**：`exit` 只 `break` 并 remove ini，没有 `pthread_join` UVC/RTSP
  线程，也没有 `RK_MPI_SYS_Exit` 前的完整资源释放；后续改造时应补齐。
- 代码还有若干边界/健壮性问题：`param.c` 路径 `memcpy` 未检查长度、
  `uvc_mpi_config.c` 的 `get_file_size`/`mmap` 异常处理不足、
  `rk_media_*` 隐式声明（ARM32 可链接，但应补头文件/声明）。

### 3.2 媒体与 UVC/RTSP 路径

- `common/rockit` 提供：
  - `smart_door_pipe_rtsp_start/stop`（VI/VENC/RTSP 推流，音频可选）；
  - `smart_door_pipe_ai_aenc` / `smart_door_pipe_adec_ao`（音频 AI/AO，需要
    ACodec/麦克风/扬声器或外部音频设备）；
  - `smart_door_pipe_uv` 实际在 `common/uvc` 中，通过 `uvc_start()` 启动；
- `common/uvc` 是**较老的 UVC 实现**，与当前 `project/solutions/uvc/app/uvc_app/uvc`
  不是同一份代码：
  - smart_door 版没有 `uvc_app_tiny` 后来的 OSD/PU、事件线程 select 优化、
    STREAMOFF/ISP reset 修复、UVC request 入队跟踪配套逻辑等；
  - smart_door 的 `camera_control.c` 是空 stub，ISP 由 `main.c` 的
    `rkaiq_3a`/`rkaiq_3A_server` 管理；`uvc_app_tiny` 则由
    `camera_control_init()` 调用 `rk_isp_init()`；
  - smart_door 自带 `common/uvc/uvc_mpi_cfg.conf`：`uvc_enable_vpss` 为 `on`、
    VI channel 1；当前 `uvc_app_tiny` 已验证的配置是 `uvc_enable_vpss: off`、
    VI channel 0，并带 30fps/分辨率约束。两套配置不能直接混用；
  - smart_door 安装路径把配置放到 `root/usr/share*rkuvc.ini` /
    `uvc_mpi_cfg.conf`，但 `uvc_mpi_config.c` 优先读
    `/usr/share/uvc_mpi_cfg.conf`，原始备份路径写死 `/oem/usr/share/uvc_mpi_cfg.conf`；
    部署时要保证 `/usr/share` 下有文件（或补齐 `/oem/usr/share`）；
  - 旧 `usb_config.sh` 会自己重建 `/sys/kernel/config/usb_gadget/rockchip`，与当前板
    板级 overlay 的 `S50usbdevice` + `/usr/sbin/luckfox-usb-gadget.sh` 管理方式冲突；
    当前 `uvc_app_tiny` 已删除该脚本，不应再引入。

## 4. 当前平台硬件/运行条件

已在板上确认：

- 型号：`Luckfox Pico Pro Max`，RV1106G3；
- 内存：约 180 MB 可见；
- 存储：
  - rootfs `/`：181.3 MB，约 48.6 MB 可用；
  - `/oem`：20.2 MB，约 3.9 MB 可用；
  - `/userdata`：2.2 MB，基本不可用于大文件；
- 显示屏/触摸/麦克风/扬声器：无；
- 摄像头：SC3336；`/etc/iqfiles` 指向 `/oem/usr/share/iqfiles`，含
  `sc3336_CMK-OT2119-PC1_30IRC-F16.json`，没有 `sc3338`；
- 内核：`5.10.160-rt89 #8 PREEMPT_RT`，`CONFIG_SND_SEQUENCER=y`，
  `/dev/snd/seq` 存在；`CONFIG_USB_CONFIGFS_F_UVC=y`、`CONFIGFS_FS=y`、
  UVC gadget 驱动和当前 rootfs 的 `S50usbdevice` 可用；
- USB 当前工作模式：默认 `ncm-adb`（CDC-NCM + ADB，板端 USB 地址 172.32.0.93），由板级
  `/etc/init.d/S50usbdevice` + `/usr/sbin/luckfox-usb-gadget.sh` 管理；切到
  `uvc-ncm-adb` 使用 `/usr/sbin/luckfox-usb-gadget.sh uvc-ncm-adb`，设备切换会短暂断开
  USB 网络；
- 模块：`/oem/usr/ko` 中 41 个 `.ko` 的 vermagic 为旧 `5.10.160`（非 RT），
  与当前 `5.10.160-rt89` 不匹配，`lsmod` 为空；
- 已完成的本地构建验证：`rv1106_normal` 交叉编译通过（有 `rk_media_*`
  隐式声明 warning），二进制静态链接主要媒体库，大小约 9.0 MB；尚未部署/启动；
- `./build.sh driver` 尝试重建模块时，内核 in-tree 模块已生成匹配
  `5.10.160-rt89` 的 `kernel_drv_ko`（如 `sc3336.ko`、`video_rkisp.ko`），
  但随后在 `sysdrv/drv_ko/wifi/rtl8188ftv` 失败：
  - 该 WiFi 外部模块编译时用了未打 RT 补丁的
    `sysdrv/source/kernel` 头文件路径，导致 modpost 报 `mutex_lock`/
    `mutex_unlock`/`__mutex_init`/`mutex_lock_interruptible` undefined；
  - `rockit.ko`/`mpp_vcodec.ko` 当前仍是 `sysdrv/drv_ko/out` 里的旧预编译
    `5.10.160` 版本，尚未重建为 RT 版本。

## 5. 建议的改造与验证路线（后续执行）

优先级按“先让真实 UVC 出图，再考虑 RTSP/音频/人脸”：

### 阶段 A：最小验证 `rv1106_normal` + SC3336 + UVC

1. **修复传感器与启动代码**（`rv1106_normal/main.c`）：
   - `sc3338` → `sc3336`；
   - 禁用/删除 `ENABLE_GET_STREAM` 的 `GetMediaBuffer0()` 启动调用；
   - 改用当前板验证过的标准 ISP 初始化路径（或为
     `rkaiq_3A_server` 增加非 Thunder Boot fallback），避免 `/dev/mem` +
     `rk_iqbin_addr` 缺失导致退出；
   - 默认自动启动 `uvc_start()`，并保留 `/tmp/smart_door.ini` 控制/退出；
   - 修复退出时的线程回收与 `RK_MPI_SYS_Exit()`。
2. **UVC 栈选择**：
   - 优先尝试复用/移植 `project/solutions/uvc/app/uvc_app/uvc` 的较新
     UVC 栈与配置（与 SC3336、当前内核已配套验证），保留 smart_door
     主流程/命令界面；
   - 若先用 `common/uvc` 老栈，需把 `uvc_mpi_cfg.conf` 调整到当前有效的
     VI channel/VPSS 配置（参考 `uvc_app_tiny/config_ini`），并验证
     STREAMON/STREAMOFF 后 ISP 不丢参数。
3. **部署位置与启动脚本**：
   - 把 `smart_door` 放 rootfs（例如 `/usr/local/bin/smart_door` 或
     `/usr/bin/smart_door`）以避免占满 `/oem`；配置文件放到 `/usr/share/`；
   - 启动前用板级 `/usr/sbin/luckfox-usb-gadget.sh uvc-ncm-adb` 配置 UVC+NCM(+ADB)，
     不要直接跑旧 `usb_config.sh`；
   - 增加可复用的启动/停止脚本（或接入 `app.sh` 快捷入口，默认
     `RK_APP_TYPE=SMART_DOOR_RV1106_NORMAL`）。
4. **先解决模块版本**：
   - 当前 RT 内核下必须给 `/oem/usr/ko` 换上匹配 `5.10.160-rt89` 的模块
     （至少相机/ISP/MPP/RGA/rockit/rockit 相关 + `rk_dvbm`、`videobuf2*`、
     `sc3336`、`video_rkisp/cif`、`phy-rockchip-csi2-dphy*`、`rga3`、
     `mpp_vcodec`、`rockit` 等）；
   - 需要修复外部模块构建：
     - WiFi 驱动构建改用板级 patched `kernel_src` 而不是
       `sysdrv/source/kernel`（或跳过 WiFi 模块）；
     - `rockit`/`kmpp` 不能只复用旧的 release 预编译 `.ko`，需针对当前内核
       重新编译并确认 vermagic；
   - 如果短期只想验证应用，可临时用旧非 RT 5.10.160 内核启动（只切 `boot`
     分区，不动 rootfs），但会失去 RT 测试条件；应优先修 RT 模块，避免反复全量
     重刷。
5. **主机侧 UVC 验证**：
   ```bash
   # 板端配置 UVC+NCM 后
   lsusb | grep -i -E '2207|uvc|camera'
   v4l2-ctl --list-devices
   v4l2-ctl -d /dev/video0 --list-formats-ext   # 预期 MJPEG/H264/H265
   ffmpeg -f v4l2 -input_format mjpeg -video_size 640x480 -framerate 30 \
     -i /dev/video0 -t 5 -f null -benchmark -
   ffplay -fflags nobuffer -flags low_delay -probesize 32 -analyzeduration 0 \
     -f v4l2 -input_format mjpeg -video_size 1280x720 -framerate 30 -i /dev/video0
   ```
   预期看到 `rk3xxx: UVC Camera`，且 CDC-NCM 仍能 `ping 172.32.0.93`；
   确认 UVC 帧率、串流启停、退出后重新启动都正常。

### 阶段 B：后续按需验证

- RTSP：确认板端网络/端口，使用 VLC/ffplay 拉流；
- 音频 AI/AO：需要接麦克风/扬声器或 USB 声卡，当前无硬件不能完整验证；
- face/RMSL/IR 变体：需要额外 sensor/双摄/IR 照明、标定和模型部署，不在当前
  Pro Max 单 SC3336 板型验收范围；
- 长期运行/SPI NAND 压力：遵循已有 pitfall，避免频繁 kill -9/反复重连
  pipeline。

## 6. 预期需要的改动文件（后续阶段）

| 文件 | 计划 |
| --- | --- |
| `smart_door/rv1106_normal/main.c` | sensor `sc3336`、禁用 debug 拉流、标准 ISP 流程/自动 UVC、退出清理 |
| `smart_door/rv1106_normal/CMakeLists.txt` 或 `Makefile` | 二进制安装到 rootfs/可选 strip；可选裁剪 face 不参与编译 |
| `smart_door/common/uvc/*` | 视测试结果移植 `uvc_app_tiny` 新版 UVC 栈或更新旧配置 |
| `smart_door/common/isp/isp.c` / `rkaiq_3A` | 正常启动 ISP 初始化 fallback，避免 Thunder Boot `/dev/mem` 路径 |
| `project/scripts/debug/app.sh` | 增加 `smart_door` 快捷入口（默认 `SMART_DOOR_RV1106_NORMAL`） |
| 部署脚本/文档 | UVC+NCM 配置、启动/停止、主机验证命令、模块同步步骤 |
| `sysdrv/drv_ko/*` | 外部 WiFi/Rockit/KMPP 模块在 RT 内核下的构建路径与预编译复用问题 |

## 7. 参考文件

- `project/app/rk_smart_door/Makefile`
- `project/app/rk_smart_door/smart_door/CMakeLists.txt`
- `project/app/rk_smart_door/smart_door/rv1106_normal/main.c`
- `project/app/rk_smart_door/smart_door/common/rockit/*`
- `project/app/rk_smart_door/smart_door/common/uvc/*`
- `project/app/rk_smart_door/smart_door/common/rkaiq_3A/rkaiq_3A_server.c`
- `project/solutions/uvc/app/uvc_app/`（当前板已验证的 UVC 实现）
- `docs/topics/uvc-app.md`、`docs/topics/preempt-rt.md`、`docs/customization/applications.md`

---

**文档导航**：[文档首页](../README.md) · [入门指南](../getting-started/README.md) · [定制开发](../customization/README.md) · [深入参考](../reference/README.md) · [专题研究](README.md) · [工程历史](../history/README.md)
