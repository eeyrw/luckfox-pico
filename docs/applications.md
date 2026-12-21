# `project/app/` 用户态应用说明

`project/app/` 是 SDK 提供的用户态参考应用集合，覆盖 IPC 主程序、Web 后端、智能门锁、
UVC/UAC 摄像头、Wi-Fi 工具以及 fastboot 相关程序。它不是单一工程，而是由一个顶层
`Makefile` 统一驱动的多个独立包；每个包有自己的 Makefile、CMake 工程、预置库或配置。

> 当前目标板（RV1106 Pico Pro Max / SPI NAND / Buildroot）按普通 SBC 使用：
> BoardConfig 默认 `RK_APP_TYPE` 为空，基础固件不包含应用、也不注册默认启动 daemon。
> 每个应用单独编译并部署实验，例如 `./project/scripts/debug/app.sh uvc_tiny all`。

## 1. 顶层构建模型

顶层文件只有：

- `project/app/Makefile`
- `project/app/Makefile.param`

`Makefile` 中的 `app_src` 为：

```make
app_src := $(wildcard ./*/Makefile ./component/fastboot_server/Makefile)
```

即顶层会依次进入每个一级应用目录（`rkipc/`、`ipcweb/`、`rk_smart_door/`、
`uvc_app_tiny/`、`wifi_app/`、`fastboot_client/`）以及 `component/fastboot_server/`。
其他 `component/*` 不在此循环中，由具体应用 Makefile 按需递归调用：

- `rkipc` 依赖 `third_libs`、`rkfsmk`
- `rk_smart_door` 依赖 `third_libs`
- `component/lvgl` 依赖 `third_libs`，但顶层 `Makefile` 当前没有直接遍历 `component/lvgl`
- `component/rkadk` 依赖 `third_libs`、`rkfsmk`，同样未在顶层直接遍历

每个应用目录的 `Makefile` 在 `all` 中根据 BoardConfig 变量决定是否生成真正的编译目标；
未匹配时只执行 `echo build xxx done`，因此 `./build.sh app` 总是遍历所有应用，但只编译
被 `RK_APP_TYPE` / `RK_ENABLE_*` 选中的包。

### 1.1 选择变量

| 变量 | 作用 |
| --- | --- |
| `RK_APP_TYPE` | 选择要构建的参考应用/变体，可包含多个 token（空格分隔） |
| `RK_ENABLE_WIFI` | `y` 时强制构建 `wifi_app` |
| `RK_ENABLE_WIFI_CHIP` | 选择 Wi-Fi 芯片相关分支（如 `AIC8800DC`、`ATBM6441`、`HI3861L`、`AP6XXX`） |
| `RK_ENABLE_FASTBOOT` | 使能 Rockchip Thunder Boot（源码中简称 fastboot/TB）相关客户端/服务端；不是 Android USB fastboot 协议 |
| `RK_APP_IPCWEB_BACKEND` | `y` 时构建 `ipcweb` 后端 |
| `RK_BUILD_APP_TO_OEM_PARTITION` | 影响 `smart_door` 等安装根路径及最终应用打包位置 |
| `LF_WIFI_SSID` / `LF_WIFI_PSK` | `build_app` 生成 `wpa_supplicant.conf`，不写入源码树 |

当前仓库常见板级取值：

- Buildroot RV1106 板：`RKIPC_RV1106`（`RK_ENABLE_WIFI=y` 时附带构建 `wifi_app`）
- Buildroot RV1103 板：`RKIPC_RV1103`
- Busybox fastboot 板：`RK_FASTBOOT_SERVER SMART_DOOR_RV1106_NORMAL`
- 86Panel：`RK_WIFI_APP`（仅 Wi-Fi 应用）

`RK_APP_TYPE` 完整可选值可在各应用 `Makefile` 的 `info` 目标或条件判断中查看，主要分为：

- IPC：`RKIPC_RV1106`、`RKIPC_RV1103`、`RKIPC_RV1106_DUAL_IPC`、
  `RKIPC_RV1106_AIISP`、`RKIPC_RV1106_WAKEUP_IPC`、`RKIPC_RV1106_BATTERY_IPC`、
  `RKIPC_RV1106_BATTERY_IPC_TUYA`、`RKIPC_RV1126_RKMEDIA`、`RKIPC_RV1126_ROCKIT`、
  `RKIPC_RV1126_SNAPSHOT`、`RKIPC_RV1126_BATTERY_IPC`、`RKIPC_RV1126_DUAL_IPC`、
  `RKIPC_RV1126_AIISP`、`RKIPC_RK3588`、`RKIPC_RK3588_MULTI_IPC`
- 智能门锁：`SMART_DOOR_RV1106_RMSL`、`SMART_DOOR_RV1106_NORMAL`、
  `SMART_DOOR_RV1106_IR_FACE`、`SMART_DOOR_RV1103_RMSL`
- UVC：`UVC_TINY`
- Wi-Fi：`RK_WIFI_APP`
- Fastboot：`RK_FASTBOOT_CLIENT`、`RK_FASTBOOT_SERVER`、
  `RK_FASTBOOT_CLIENT_DUAL_CAMERA`
- 组件内部预留：`RKCVR_RV1106`、`RKCVR_RV1126`、`FACIAL_GATE_RV1106_NORMAL`

### 1.2 板级隔离输出（当前构建方式）

`project/app/Makefile.param` 根据 `output/config/board.mk` 加载板级配置，并把应用中间目录
指向当前板的工作区：

- 每个包的输出目录：`<RK_WORK_DIR>/app_pkg/<包目录名>`
- 每个包的 CMake 构建目录：`<RK_WORK_DIR>/app_build/<包目录名>`
- 应用汇总输出：`<RK_WORK_DIR>/app/`
- 最终复制到板级输出：`output/boards/<board>/out/app_out/`
- Wi-Fi 配置：`output/boards/<board>/out/wifi/wpa_supplicant.conf`

`<RK_WORK_DIR>` 默认是 `output/boards/<board>/work`。这样切换 BoardConfig 时，不同板之间的
应用库、可执行文件、Wi-Fi 安装目录不会互相复用。

`app_out` 中常见内容：

```text
app_out/
├── bin/         # rkipc 等可执行文件
├── lib/         # 应用依赖的库
├── include/     # 部分应用导出的头文件
├── share/       # rkipc.ini、字体、OSD 资源、脚本等
└── root/        # 安装到 rootfs 的文件（如 wifi 配置、启动脚本）
```

## 2. 应用目录逐个说明

### 2.1 `rkipc/` —— IPC 主应用（核心参考实现）

```text
project/app/rkipc/
├── Makefile
└── rkipc/
    ├── CMakeLists.txt          # 顶层 CMake，按 RK_APP_TYPE 选择子目录
    ├── cmake/                  # 版本生成
    ├── common/                 # 公共模块
    │   ├── audio/              # 音频、AEC/ANR、对讲
    │   ├── event/              # 事件/报警
    │   ├── isp/                # ISP 参数
    │   ├── ivm/                # 智能视觉/移动侦测相关
    │   ├── network/            # 网络
    │   ├── osd/                # OSD、字体、图片资源
    │   ├── param/              # 配置参数
    │   ├── region_clip/        # 区域裁剪
    │   ├── rockiva/            # RockIVA 集成
    │   ├── roi/                # ROI 编码
    │   ├── rtmp/ rtsp/         # 推流与 RTSP
    │   ├── socket_server/      # 与 Web 后端通信的 socket 服务
    │   ├── storage/            # 存储
    │   ├── system/             # 系统控制
    │   ├── sysutil/            # 系统工具
    │   ├── tuya_ipc/           # 涂鸦 IPC 适配
    │   └── vendor_storage/     # 厂商存储
    ├── lib/                    # 按工具链预置的 libwpa_client/libtuya_* 等
    ├── docs/                   # 原厂 RKIPC 开发指南（中/英）
    └── src/                    # 各芯片/产品变体实现
        ├── rv1106_ipc/         # 当前默认板使用
        ├── rv1103_ipc/
        ├── rv1106_dual_ipc/、rv1106_aiisp_ipc/、rv1106_wakeup_ipc/ ...
        ├── rv1126_ipc_rkmedia/、rv1126_ipc_rockit/、rv1126_snapshot/ ...
        ├── rk3588_ipc/、rk3588_multi_ipc/
        └── rv1106_v4l2_drm/    # V4L2/DRM 最小示例变体（CMake 未直接挂接）
```

- 构建方式：CMake，`Makefile` 根据 `RK_APP_TYPE` 只传一个 `COMPILE_FOR_*` 开关给
  `CMakeLists.txt`；每个变体目录生成一个 `rkipc` 可执行文件，并安装
  `share/rkipc*.ini`、`lib/libwpa_client.so`、`bin/RkLunch.sh`、`bin/RkLunch-stop.sh`、
  OSD 图片/字体等。
- 依赖：媒体库（`rockit`、`rkaiq`、`rga`、`mpp`、`drm` 等）、`component/third_libs`、
  `component/rkfsmk`；`Makefile` 中的 `rkipc-build` 目标依赖 `rkfsmk-build` 和
  `thirdlibs-build`。
- 启动脚本 `RkLunch.sh` 会加载 `/oem/usr/etc/init.d` 下的脚本、读取 `/userdata/rkipc.ini`、
  根据 sensor 驱动选择默认 ini、加载 `/oem/usr/ko/insmod_ko.sh` 驱动并启动网络。
- 当前 RV1106 默认变体安装的 ini 包括 `rkipc-300w/400w/500w/800w/mia1321/mis5001`，
  启动脚本会根据实际 sensor 选择默认配置。

### 2.2 `ipcweb/` —— Web 后端参考实现

- 目录：`project/app/ipcweb/ipcweb-backend/`，C++ 工程，使用 CMake；原有 README 描述了
  Host/目标两套构建依赖（Boost、cgicc、nlohmann-json、jwt-cpp 等）。
- 顶层 Makefile 由 `RK_APP_IPCWEB_BACKEND=y` 控制，未开启时只打印 done。
- 包内自带 `ipcweb-env-arm/` 预编译环境（头文件、库、nginx 配置、init 脚本）和
  `www-rkipc/` Web 前端资源；Makefile 会把预置环境复制到包 staging，再用 CMake 构建
  `ipcweb-backend` 并通过 socket 调用 `rkipc`。
- 默认目标板配置未开启 `RK_APP_IPCWEB_BACKEND`。

### 2.3 `rk_smart_door/` —— 智能门锁/门禁示例

- 目录：`project/app/rk_smart_door/smart_door/`
- 由 `RK_APP_TYPE` 四条分支选择：`SMART_DOOR_RV1106_RMSL`、`SMART_DOOR_RV1106_NORMAL`、
  `SMART_DOOR_RV1106_IR_FACE`、`SMART_DOOR_RV1103_RMSL`。
- 公共代码在 `common/`：`face/`、`isp/`、`rkaiq_3A/`、`rockit/`、`smart_ir/`、`uart/`、
  `uvc/` 等；变体目录实现各自主流程，`rv1106_rmsl/` 还包含 `wifi/`、`configs/` 等资源。
- 安装路径受 `RK_BUILD_APP_TO_OEM_PARTITION` 影响（板级后处理脚本会裁剪 OEM 内容）。
- 依赖 `component/third_libs`。

### 2.4 `uvc_app_tiny/` —— UVC/UAC 摄像头示例

- `RK_APP_TYPE` 包含 `UVC_TINY` 且芯片为 RV1106 时构建。
- 目录 `uvc_app/` 是 C 应用（`main.c`、`uvc/`、`uac/`、`isp/`、`param/`），
  提供 USB Video Class / USB Audio Class 设备示例；`config_ini/` 放默认
  `rkuvc.ini`、`uvc_mpi_cfg.conf`，另有 `usb_config.sh`、`RkLunch.sh` 等启动/配置脚本。
- 有 `RK_ENABLE_FASTBOOT` 相关 CMake 分支；当前 Buildroot 默认板未选择 `UVC_TINY`。
- 单独试跑步骤（编译、部署 `/oem`、手动运行、主机预览）见
  [uvc-app.md](uvc-app.md)，或直接用 `project/scripts/debug/app.sh`。

### 2.5 `wifi_app/` —— Wi-Fi 工具与守护程序

这是目录内容最杂的包之一，包含：

- `wifi/`：RK Wi-Fi 用户态守护程序/库（`librkwifibt.so`、`rkwifi_server`、
  `wifi_start.sh`、按芯片条件编译的 `hisi_tools`、`atbm6441` 分支）。
- 第三方源码/压缩包：`wpa_supplicant-2.6/`、`hostapd-2.6/`、
  `wpa_supplicant_hostapd-0.8_rtw-2-.../`、`libnl-3.4.0.tar.gz`（运行时解压/编译这些包）。
- 预置二进制：`precompile/<toolchain>/{bin,lib}`（当前为 uclibc 工具链的
  `dnsmasq`、`iperf`、`libintl`）。
- 固件：`AP6256/` 下的 nvram 与 firmware bin。
- 配置与脚本：`bin/wifi_start.sh`、`wpa_supplicant_rv1126.conf` 等。

构建触发条件：`RK_ENABLE_WIFI=y` 或 `RK_APP_TYPE` 包含 `RK_WIFI_APP`。构建结果安装到
`app_out/root/`（包括 `usr/bin`、`usr/lib`、`etc/wpa_supplicant.conf` 等），
其中 `wpa_supplicant.conf` 来自 `build.sh` 生成的 `output/out/wifi/wpa_supplicant.conf`。
`RK_ENABLE_WIFI_CHIP` 会影响部分分支（例如 `HI3861L`、`ATBM6441` 代码选择，`AP6XXX`
固件复制）；其他 Wi-Fi 芯片驱动主要在 `sysdrv/drv_ko/wifi/` 下编译内核模块。

> 注意：`wifi_app` 会在其源码目录下解压第三方源码、生成 `.o` 等；结果二进制已经改为写入
> 板级工作区，不再覆盖源码树的 `wifi/librkwifibt.so`。

### 2.6 `fastboot_client/`

> 这里的 fastboot 指 Rockchip **Thunder Boot** 快速启动技术（TB），不是 Android `fastboot` 刷机协议。详细说明见 [debug-update.md](debug-update.md#fastboot-到底是什么)。

- 单文件 `fastboot_client.c`，由 `Makefile` 直接用 GCC 编译。
- 触发条件：`RK_ENABLE_FASTBOOT=y` 且 `RK_APP_TYPE` 包含 `RK_FASTBOOT_CLIENT`。
- 它是一个板端 fastboot/低功耗唤醒场景的示例客户端：使用 `rkaiq`、`rockit`、`rtsp_demo`、
  `smartIr`、`rk_meta` 等接口做编码、RTSP、红外控制与传感器初始化。
- 当前 fastboot 参考板使用 `RK_FASTBOOT_SERVER` + `SMART_DOOR_RV1106_NORMAL`，未选中该客户端。

### 2.7 `component/`

| 子目录 | 作用 | 触发/使用方式 |
| --- | --- | --- |
| `fastboot_server/` | 板端 fastboot 服务，多个源码变体（普通/多摄/双摄），并安装 `osd_image.data` | 顶层遍历；`RK_APP_TYPE` 含 `RK_FASTBOOT_SERVER`、`SMART_DOOR_RV1106_RMSL` 或 `RK_FASTBOOT_CLIENT_DUAL_CAMERA` 时构建 |
| `third_libs/` | 预置第三方头文件和按工具链区分的静态/动态库，复制到 `app_out` | 被 `rkipc`、`rk_smart_door` 等递归调用 |
| `rkfsmk/` | 文件系统/媒体封装辅助库（CMake 生成 `librkfsmk.so`） | 被 `rkipc`、`rkadk` 调用 |
| `lvgl/` | LVGL UI 库（按 `RK_APP_TYPE` 选择配置）和 `lv_conf.h` | 当前顶层未直接遍历，需显式调用 |
| `rkadk/` | 音视频开发套件（含 `rkadk.cfg.mk`） | 当前顶层未直接遍历，需显式调用 |

组件同样遵循 `RK_WORK_DIR/app_pkg/<name>`、`app_build/<name>` 隔离输出。

## 3. 应用构建流程

`./build.sh app` -> `project/scripts/lib/build.sh::build_app`：

1. 若 `RK_ENABLE_WIFI=y`，要求 `LF_WIFI_SSID` / `LF_WIFI_PSK` 非空，并生成
   `output/boards/<board>/out/wifi/wpa_supplicant.conf`（权限 600）。
2. 检查 `RK_APP_TYPE`，若为空则跳过。
3. 调用 `build_meta --export --media_dir <media_out>` 导出 meta 头文件。
4. `make -C project/app`：
   - 读取 `project/app/Makefile.param`（板级配置、工具链、媒体库路径）；
   - 遍历顶层 `app_src`；
   - 各包按条件编译并把结果 install 到自己的 `PKG_BIN`，再由
     `MAROC_COPY_PKG_TO_APP_OUTPUT` 复制到 `<RK_WORK_DIR>/app/`；
   - 顶层最后把 `<RK_WORK_DIR>/app/` 复制到 `output/boards/<board>/out/app_out/`。
5. 写入 `output/.../out/stamps/app.stamp`。

单应用实验可使用 `project/scripts/debug/app.sh <app> build|deploy|run`，编译产物落在
`output/out/apps/<pkg>/`，通过 SSH/rsync 放到板端 `/oem/usr/`，手动运行，不修改基础固件。

应用依赖媒体输出 `<RK_WORK_DIR>/media`（`include/`、`lib/`）和 PC 工具目录，因此完整构建
顺序是 `sysdrv -> media -> app -> firmware`；单独执行 `./build.sh app` 前需先完成
`./build.sh media`。

## 4. 当前组织现状与后续整理建议

在不改变厂商功能的前提下，可以观察到以下问题，适合作为后续重构项：

1. **顶层未覆盖所有组件**：`component/lvgl`、`component/rkadk` 以及部分 rkipc 变体
   （如 `rv1106_v4l2_drm`）没有接入顶层统一遍历，只能被隐式调用或根本不参与构建。
2. **条件判断重复**：`RK_APP_TYPE` 的变体判断既出现在各包 Makefile，又出现在 CMakeLists，
   新增变体需要同时改两处。
3. **第三方源码混在源码树**：`wifi_app` 将 wpa_supplicant/hostapd/libnl 解压并编译在源码目录，
   部分包（media 下也类似）仍会在源码树生成 `.o`；完全干净构建需要把这些包迁到
   `RK_WORK_DIR` 下进行 out-of-tree 构建。
4. **预置二进制较多**：`third_libs`、`rkipc/lib/<toolchain>`、`wifi_app/precompile` 等保存了
   多套架构/工具链二进制，仓库体积大，建议在文档中明确每套二进制的来源与更新方式，
   或迁移到独立资源包/下载脚本。
5. **板级示例与产品代码混杂**：`ipcweb`、`smart_door`、`uvc_app_tiny` 等模板代码带有完整
   产品资源，当前板型实际只使用一部分；文档中已按实际触发条件区分。
6. **`project/cfg-all-items-introduction.txt` 与代码存在偏差**：部分新变量（如
   `RK_APP_IPCWEB_BACKEND`、`RK_BUILD_APP_TO_OEM_PARTITION`）说明较简略，后续可统一迁移到
   `docs/` 并补充变量参考表。
